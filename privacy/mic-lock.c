// mic-lock: hold every sound card's capture switches off while the microphone switch is off.
// Run by privacy-mic.service; takes no arguments and reads no environment but NOTIFY_SOCKET.
//
// Removing the capture PCM nodes stops new opens, but whoever already has one open (PipeWire, or
// an app talking to ALSA directly) keeps recording. A capture switch is the hardware mute in
// front of the converter (on the ALC289 it mutes the one ADC every mic goes through), so with it
// off an open capture stream carries silence. Each switch is locked to this process's file: the
// kernel refuses every other writer (EPERM) until this process closes it, so nothing running as
// the user can turn it back on through the mixer. Raw HDA verbs, the way around the mixer, are
// refused by mic-guard.bpf.c.
//
// If an unprivileged process pre-locked a capture control via SNDRV_CTL_IOCTL_ELEM_LOCK before
// mic-off, mic-lock terminates that owner PID and retries; if the lock or mute still fails, it
// fails closed (exits 1 without READY=1 and without restoring controls) instead of silently
// reporting success.
//
// Cards present at start, any that appear later (via inotify on /dev/snd), and mixer elements
// added later (via SNDRV_CTL_EVENT_MASK_ADD) are held; cards that go away are let go.
// On SIGTERM or SIGINT the switches get back the values they had, then the locks go with the
// files. Exit codes: 0 stopped cleanly, 1 fatal error.
//
// Build: cc -O2 -Wall -Wextra -o mic-lock mic-lock.c -lsystemd
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/inotify.h>
#include <sys/ioctl.h>
#include <sys/signalfd.h>
#include <time.h>
#include <unistd.h>

#include <sound/asound.h>
#include <systemd/sd-daemon.h>

#define MAX_CARDS 32
#define MAX_HELD 256

struct held {
    int card;
    int is_switch;
    struct snd_ctl_elem_value saved;
};

static int fds[MAX_CARDS];
static struct held held[MAX_HELD];
static int nheld;

static int ends_with(const char *name, const char *suffix)
{
    size_t n = strnlen(name, SNDRV_CTL_ELEM_ID_NAME_MAXLEN), s = strlen(suffix);
    return n >= s && memcmp(name + n - s, suffix, s) == 0;
}

static int is_capture_switch(const char *name)
{
    return ends_with(name, "Capture Switch") ||
           ends_with(name, "Capture Mute") ||
           ends_with(name, "Mic Switch") ||
           ends_with(name, "Mic Mute");
}

static int is_capture_volume(const char *name)
{
    return ends_with(name, "Capture Volume") ||
           ends_with(name, "Mic Volume");
}

static int already_held(int card, const struct snd_ctl_elem_id *id)
{
    for (int i = 0; i < nheld; i++) {
        if (held[i].card == card && held[i].saved.id.numid == id->numid)
            return 1;
    }
    return 0;
}

static int card_has_switch(int card)
{
    for (int i = 0; i < nheld; i++) {
        if (held[i].card == card && held[i].is_switch)
            return 1;
    }
    return 0;
}

static void drop_card(int card)
{
    int dst = 0;

    if (card >= 0 && card < MAX_CARDS && fds[card] >= 0) {
        close(fds[card]);
        fds[card] = -1;
    }
    for (int i = 0; i < nheld; i++) {
        if (held[i].card != card)
            held[dst++] = held[i];
    }
    nheld = dst;
}

// Lock, save and mute one element.
// Returns: 0 held (or skipped non-writable/non-matching type), -1 ENODEV (card gone), -2 fatal.
static int hold(int card, const struct snd_ctl_elem_id *id, int allow_integer)
{
    struct snd_ctl_elem_info info = { .id = *id };
    struct snd_ctl_elem_value value = { .id = *id };
    struct held *h;

    if (already_held(card, id))
        return 0;
    if (ioctl(fds[card], SNDRV_CTL_IOCTL_ELEM_INFO, &info) < 0) {
        if (errno == ENODEV)
            return -1;
        fprintf(stderr, "card %d '%s': info: %s\n", card, (const char *)id->name, strerror(errno));
        return -2;
    }
    if (!(info.access & SNDRV_CTL_ELEM_ACCESS_WRITE))
        return 0;
    if (!allow_integer) {
        if (info.type != SNDRV_CTL_ELEM_TYPE_BOOLEAN)
            return 0;
    } else {
        if (info.type != SNDRV_CTL_ELEM_TYPE_INTEGER && info.type != SNDRV_CTL_ELEM_TYPE_INTEGER64)
            return 0;
    }
    unsigned int max_count = (info.type == SNDRV_CTL_ELEM_TYPE_INTEGER64) ? 64 : 128;
    if (info.count > max_count || nheld >= MAX_HELD) {
        fprintf(stderr, "card %d '%s': too many values or held controls (%u / %d)\n",
                card, (const char *)id->name, info.count, nheld);
        return -2;
    }
    if (ioctl(fds[card], SNDRV_CTL_IOCTL_ELEM_LOCK, &info.id) < 0) {
        if (errno == ENODEV)
            return -1;
        if (errno == EPERM || errno == EBUSY) {
            struct snd_ctl_elem_info cur = { .id = info.id };
            if (ioctl(fds[card], SNDRV_CTL_IOCTL_ELEM_INFO, &cur) == 0 &&
                cur.owner > 1 && cur.owner != getpid()) {
                fprintf(stderr, "card %d '%s': locked by pid %d; terminating holder\n",
                        card, (const char *)id->name, (int)cur.owner);
                kill(cur.owner, SIGKILL);
                for (int tries = 0; tries < 20; tries++) {
                    struct timespec ts = { .tv_sec = 0, .tv_nsec = 10 * 1000 * 1000 };
                    nanosleep(&ts, NULL);
                    if (ioctl(fds[card], SNDRV_CTL_IOCTL_ELEM_LOCK, &info.id) == 0)
                        goto locked_ok;
                    if (errno == ENODEV)
                        return -1;
                }
            }
        }
        fprintf(stderr, "card %d '%s': lock: %s\n", card, (const char *)id->name, strerror(errno));
        return -2;
    }
locked_ok:
    h = &held[nheld];
    h->card = card;
    h->is_switch = !allow_integer;
    h->saved.id = info.id;
    if (ioctl(fds[card], SNDRV_CTL_IOCTL_ELEM_READ, &h->saved) < 0) {
        int err = errno;
        ioctl(fds[card], SNDRV_CTL_IOCTL_ELEM_UNLOCK, &info.id);
        if (err == ENODEV)
            return -1;
        fprintf(stderr, "card %d '%s': read: %s\n", card, (const char *)id->name, strerror(err));
        return -2;
    }
    value.id = info.id;
    if (info.type == SNDRV_CTL_ELEM_TYPE_INTEGER) {
        for (unsigned int c = 0; c < info.count; c++)
            value.value.integer.value[c] = info.value.integer.min;
    } else if (info.type == SNDRV_CTL_ELEM_TYPE_INTEGER64) {
        for (unsigned int c = 0; c < info.count; c++)
            value.value.integer64.value[c] = info.value.integer64.min;
    }
    // For BOOLEAN, zero-initialized value sets every channel off.
    if (ioctl(fds[card], SNDRV_CTL_IOCTL_ELEM_WRITE, &value) < 0) {
        int err = errno;
        ioctl(fds[card], SNDRV_CTL_IOCTL_ELEM_UNLOCK, &info.id);
        if (err == ENODEV)
            return -1;
        fprintf(stderr, "card %d '%s': write: %s\n", card, (const char *)id->name, strerror(err));
        return -2;
    }
    nheld++;
    fprintf(stderr, "card %d '%s': held %s\n", card, (const char *)id->name,
            allow_integer ? "at min volume" : "off");
    return 0;
}

// Scan an open card's mixer controls and lock/mute any unheld capture controls.
// Returns 0 on success (or if card vanished), or -1 on fatal error.
static int scan_card(int card)
{
    struct snd_ctl_elem_list list = { 0 };
    struct snd_ctl_elem_id *ids;
    int ret = 0;

    if (card < 0 || card >= MAX_CARDS || fds[card] < 0)
        return 0;
    if (ioctl(fds[card], SNDRV_CTL_IOCTL_ELEM_LIST, &list) < 0) {
        int err = errno;
        if (err != ENODEV)
            fprintf(stderr, "card %d: elem list: %s\n", card, strerror(err));
        drop_card(card);
        return err == ENODEV ? 0 : -1;
    }
    ids = calloc(list.count, sizeof(*ids));
    if (!ids && list.count) {
        perror("calloc");
        drop_card(card);
        return -1;
    }
    list.space = list.count;
    list.pids = ids;
    if (ioctl(fds[card], SNDRV_CTL_IOCTL_ELEM_LIST, &list) < 0) {
        int err = errno;
        if (err != ENODEV)
            fprintf(stderr, "card %d: elem list: %s\n", card, strerror(err));
        free(ids);
        drop_card(card);
        return err == ENODEV ? 0 : -1;
    }
    for (unsigned int i = 0; i < list.used && ret == 0; i++) {
        if (ids[i].iface == SNDRV_CTL_ELEM_IFACE_MIXER &&
            is_capture_switch((const char *)ids[i].name))
            ret = hold(card, &ids[i], 0);
    }
    if (ret == 0 && !card_has_switch(card)) {
        for (unsigned int i = 0; i < list.used && ret == 0; i++) {
            if (ids[i].iface == SNDRV_CTL_ELEM_IFACE_MIXER &&
                is_capture_volume((const char *)ids[i].name))
                ret = hold(card, &ids[i], 1);
        }
    }
    free(ids);
    if (ret == -1) {
        drop_card(card);
        return 0;
    }
    if (ret < 0) {
        drop_card(card);
        return -1;
    }
    return 0;
}

// Open one card and hold its capture controls. Returns 0 (also when the card does not exist),
// or -1 on a fatal error.
static int hold_card(int card)
{
    char path[32];
    int subscribe = 1;

    if (card < 0 || card >= MAX_CARDS || fds[card] >= 0)
        return 0;
    snprintf(path, sizeof(path), "/dev/snd/controlC%d", card);
    fds[card] = open(path, O_RDWR | O_CLOEXEC | O_NONBLOCK);
    if (fds[card] < 0) {
        if (errno == ENOENT || errno == ENODEV)
            return 0;
        fprintf(stderr, "%s: %s\n", path, strerror(errno));
        return -1;
    }
    // Events wake the poll below when the card goes away or registers new controls.
    if (ioctl(fds[card], SNDRV_CTL_IOCTL_SUBSCRIBE_EVENTS, &subscribe) < 0) {
        int err = errno;
        if (err != ENODEV)
            fprintf(stderr, "%s: %s\n", path, strerror(err));
        drop_card(card);
        return err == ENODEV ? 0 : -1;
    }
    return scan_card(card);
}

static void restore(void)
{
    for (int i = 0; i < nheld; i++) {
        if (fds[held[i].card] >= 0 && ioctl(fds[held[i].card], SNDRV_CTL_IOCTL_ELEM_WRITE, &held[i].saved) < 0)
            fprintf(stderr, "card %d '%s': restore: %s\n", held[i].card, (const char *)held[i].saved.id.name,
                    strerror(errno));
    }
}

static int handle_inotify(int ifd)
{
    char buf[4096] __attribute__((aligned(__alignof__(struct inotify_event))));
    ssize_t len;

    while ((len = read(ifd, buf, sizeof(buf))) > 0) {
        for (char *p = buf; p < buf + len; ) {
            const struct inotify_event *ev = (const struct inotify_event *)p;
            int card;
            char extra;

            if (ev->len > 0 && sscanf(ev->name, "controlC%d%c", &card, &extra) == 1) {
                if (hold_card(card) < 0)
                    return -1;
            }
            p += sizeof(*ev) + ev->len;
        }
    }
    return 0;
}

int main(void)
{
    struct pollfd pfds[MAX_CARDS + 2];
    int cards[MAX_CARDS + 2];
    sigset_t term;
    int sfd, ifd, exit_code = 0;
    struct snd_ctl_event event;

    // SIGTERM and SIGINT arrive through a signalfd, so a stop is handled between writes, never
    // during one.
    sigemptyset(&term);
    sigaddset(&term, SIGTERM);
    sigaddset(&term, SIGINT);
    if (sigprocmask(SIG_BLOCK, &term, NULL) < 0 || (sfd = signalfd(-1, &term, SFD_CLOEXEC)) < 0) {
        perror("signalfd");
        return 1;
    }
    ifd = inotify_init1(IN_NONBLOCK | IN_CLOEXEC);
    if (ifd >= 0 && inotify_add_watch(ifd, "/dev/snd", IN_CREATE) < 0) {
        perror("inotify_add_watch /dev/snd");
        close(ifd);
        ifd = -1;
    }
    for (int card = 0; card < MAX_CARDS; card++)
        fds[card] = -1;
    for (int card = 0; card < MAX_CARDS; card++) {
        if (hold_card(card) < 0)
            return 1;
    }
    sd_notify(0, "READY=1");

    for (;;) {
        int n = 0, ifd_slot = -1;

        pfds[n++] = (struct pollfd){ .fd = sfd, .events = POLLIN };
        if (ifd >= 0) {
            ifd_slot = n;
            pfds[n++] = (struct pollfd){ .fd = ifd, .events = POLLIN };
        }
        int first_card = n;
        for (int card = 0; card < MAX_CARDS; card++) {
            if (fds[card] >= 0) {
                cards[n] = card;
                pfds[n++] = (struct pollfd){ .fd = fds[card], .events = POLLIN };
            }
        }
        if (poll(pfds, n, -1) < 0) {
            if (errno == EINTR)
                continue;
            perror("poll");
            exit_code = 1;
            break;
        }
        if (pfds[0].revents)
            break;
        if (ifd_slot >= 0 && (pfds[ifd_slot].revents & POLLIN)) {
            if (handle_inotify(ifd) < 0) {
                exit_code = 1;
                break;
            }
        }
        for (int i = first_card; i < n; i++) {
            if (pfds[i].revents & (POLLERR | POLLHUP | POLLNVAL)) {
                fprintf(stderr, "card %d went away\n", cards[i]);
                drop_card(cards[i]);
            } else if (pfds[i].revents & POLLIN) {
                ssize_t r;
                int need_rescan = 0;

                errno = 0;
                while ((r = read(pfds[i].fd, &event, sizeof(event))) == (ssize_t)sizeof(event)) {
                    if (event.type == SNDRV_CTL_EVENT_ELEM &&
                        event.data.elem.mask != SNDRV_CTL_EVENT_MASK_REMOVE &&
                        (event.data.elem.mask & SNDRV_CTL_EVENT_MASK_ADD))
                        need_rescan = 1;
                    errno = 0;
                }
                if (r < 0 && errno == ENODEV) {
                    fprintf(stderr, "card %d went away\n", cards[i]);
                    drop_card(cards[i]);
                } else if (need_rescan && scan_card(cards[i]) < 0) {
                    exit_code = 1;
                    break;
                }
            }
        }
        if (exit_code != 0)
            break;
    }
    if (exit_code == 0)
        restore();
    return exit_code;
}
