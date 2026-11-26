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
// Cards present at start are held; one that goes away is let go. A card that appears later needs
// no hold: udev removes its capture nodes before anyone can open them.
// On SIGTERM or SIGINT the switches get back the values they had, then the locks go with the
// files. Exit codes: 0 stopped, 1 a switch could not be held (e.g. another process locked it).
//
// Build: cc -O2 -Wall -Wextra -o mic-lock mic-lock.c -lsystemd
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/signalfd.h>
#include <unistd.h>

#include <sound/asound.h>
#include <systemd/sd-daemon.h>

#define MAX_CARDS 32
#define MAX_HELD 64
#define SUFFIX "Capture Switch"

struct held {
    int card;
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

// Lock, save and switch off one element. Returns 0, or -1 with a message printed.
static int hold(int card, const struct snd_ctl_elem_id *id)
{
    struct snd_ctl_elem_info info = { .id = *id };
    struct snd_ctl_elem_value value = { .id = *id };
    struct held *h;

    if (ioctl(fds[card], SNDRV_CTL_IOCTL_ELEM_INFO, &info) < 0) {
        fprintf(stderr, "card %d '%s': info: %s\n", card, (const char *)id->name, strerror(errno));
        return -1;
    }
    if (info.type != SNDRV_CTL_ELEM_TYPE_BOOLEAN || !(info.access & SNDRV_CTL_ELEM_ACCESS_WRITE))
        return 0;
    if (info.count > 128 || nheld == MAX_HELD) {
        fprintf(stderr, "card %d '%s': too many values\n", card, (const char *)id->name);
        return -1;
    }
    if (ioctl(fds[card], SNDRV_CTL_IOCTL_ELEM_LOCK, &info.id) < 0) {
        fprintf(stderr, "card %d '%s': lock: %s\n", card, (const char *)id->name, strerror(errno));
        return -1;
    }
    h = &held[nheld];
    h->card = card;
    h->saved.id = info.id;
    if (ioctl(fds[card], SNDRV_CTL_IOCTL_ELEM_READ, &h->saved) < 0) {
        fprintf(stderr, "card %d '%s': read: %s\n", card, (const char *)id->name, strerror(errno));
        return -1;
    }
    nheld++;
    value.id = info.id;
    // All values zero: every channel off.
    if (ioctl(fds[card], SNDRV_CTL_IOCTL_ELEM_WRITE, &value) < 0) {
        fprintf(stderr, "card %d '%s': write: %s\n", card, (const char *)id->name, strerror(errno));
        return -1;
    }
    fprintf(stderr, "card %d '%s': held off\n", card, (const char *)id->name);
    return 0;
}

// Open one card and hold its capture switches. Returns 0 (also when the card does not exist),
// or -1.
static int hold_card(int card)
{
    char path[32];
    struct snd_ctl_elem_list list = { 0 };
    struct snd_ctl_elem_id *ids;
    int subscribe = 1, ret = 0;

    snprintf(path, sizeof(path), "/dev/snd/controlC%d", card);
    fds[card] = open(path, O_RDWR | O_CLOEXEC | O_NONBLOCK);
    if (fds[card] < 0) {
        if (errno == ENOENT)
            return 0;
        fprintf(stderr, "%s: %s\n", path, strerror(errno));
        return -1;
    }
    // Events wake the poll below when the card goes away.
    if (ioctl(fds[card], SNDRV_CTL_IOCTL_SUBSCRIBE_EVENTS, &subscribe) < 0 ||
        ioctl(fds[card], SNDRV_CTL_IOCTL_ELEM_LIST, &list) < 0) {
        fprintf(stderr, "%s: %s\n", path, strerror(errno));
        return -1;
    }
    ids = calloc(list.count, sizeof(*ids));
    if (!ids && list.count) {
        perror("calloc");
        return -1;
    }
    list.space = list.count;
    list.pids = ids;
    if (ioctl(fds[card], SNDRV_CTL_IOCTL_ELEM_LIST, &list) < 0) {
        fprintf(stderr, "%s: %s\n", path, strerror(errno));
        free(ids);
        return -1;
    }
    for (unsigned int i = 0; i < list.used && ret == 0; i++) {
        if (ids[i].iface == SNDRV_CTL_ELEM_IFACE_MIXER && ends_with((const char *)ids[i].name, SUFFIX))
            ret = hold(card, &ids[i]);
    }
    free(ids);
    return ret;
}

static void restore(void)
{
    for (int i = 0; i < nheld; i++) {
        if (fds[held[i].card] >= 0 && ioctl(fds[held[i].card], SNDRV_CTL_IOCTL_ELEM_WRITE, &held[i].saved) < 0)
            fprintf(stderr, "card %d '%s': restore: %s\n", held[i].card, (const char *)held[i].saved.id.name,
                    strerror(errno));
    }
}

int main(void)
{
    struct pollfd pfds[MAX_CARDS + 1];
    int cards[MAX_CARDS + 1];
    sigset_t term;
    int sfd;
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
    for (int card = 0; card < MAX_CARDS; card++)
        fds[card] = -1;
    for (int card = 0; card < MAX_CARDS; card++) {
        if (hold_card(card) < 0) {
            restore();
            return 1;
        }
    }
    sd_notify(0, "READY=1");

    for (;;) {
        int n = 1;

        pfds[0] = (struct pollfd){ .fd = sfd, .events = POLLIN };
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
            break;
        }
        if (pfds[0].revents)
            break;
        for (int i = 1; i < n; i++) {
            if (pfds[i].revents & (POLLERR | POLLHUP | POLLNVAL)) {
                fprintf(stderr, "card %d went away\n", cards[i]);
                close(fds[cards[i]]);
                fds[cards[i]] = -1;
            } else if (pfds[i].revents & POLLIN) {
                while (read(pfds[i].fd, &event, sizeof(event)) > 0)
                    ;
            }
        }
    }
    restore();
    return 0;
}
