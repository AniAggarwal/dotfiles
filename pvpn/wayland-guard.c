#define _GNU_SOURCE
/*
 * wayland-guard — Wayland wire-protocol filter and optional PulseAudio socket
 * relay for Brave Origin.
 *
 * Runs as the host desktop user (so upstream Hyprland and pipewire-pulse see
 * SO_PEERCRED for that user) while serving sockets reachable by the isolated
 * _pvpn browser user inside pvpn's private mount namespace:
 *   1. On the Wayland socket:
 *      - Rewrites every xdg_toplevel.set_title request to "Brave Origin" so
 *        compositor IPC (e.g. hyprctl clients) never sees open tab titles.
 *      - Masks primary-selection and data-control globals
 *        (zwp_primary_selection_device_manager_v1,
 *        gtk_primary_selection_device_manager, zwlr_data_control_manager_v1,
 *        ext_data_control_manager_v1) in wl_registry.global and bind.
 *      - Allows wl_data_device_manager to bind so Chromium initializes its
 *        drag controller, while filtering wl_data_device / wl_data_source /
 *        wl_data_offer so clipboard and cross-client drags stay isolated.
 *   2. On the optional PulseAudio socket:
 *      - Raw bidirectional stream + SCM_RIGHTS (memfd) passthrough to the host's
 *        pipewire-pulse socket.
 *
 * Usage: wayland-guard <wl_upstream> <wl_listen> [<pulse_upstream> <pulse_listen>]
 */
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <poll.h>
#include <signal.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/prctl.h>
#include <sys/random.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <unistd.h>

#define MAX_CONNS 32
#define MAX_OBJS 65536
#define INBUF_SIZE 65536
#define OUTBUF_SIZE 524288
#define MAX_FDS 256
#define MAX_SEND_FDS 28
#define WL_SERVER_ID_START 0xff000000u
#define MIME_TAG_LEN 24u

enum obj_kind {
    OBJ_NONE = 0,
    OBJ_WL_REGISTRY = 1,
    OBJ_XDG_WM_BASE = 2,
    OBJ_XDG_SURFACE = 3,
    OBJ_XDG_TOPLEVEL = 4,
    OBJ_WL_DATA_DEVICE_MANAGER = 5,
    OBJ_WL_DATA_DEVICE = 6,
    OBJ_WL_DATA_SOURCE = 7,
};

enum srv_obj_kind {
    SRV_OBJ_NONE = 0,
    SRV_OBJ_WL_DATA_OFFER = 1,
};

struct channel {
    uint8_t inbuf[INBUF_SIZE];
    size_t inlen;
    uint8_t outbuf[OUTBUF_SIZE];
    size_t outlen;
    int fds[MAX_FDS];
    size_t nfds;
    bool eof;
};

struct conn {
    int cfd;
    int sfd;
    bool raw_passthrough;
    uint8_t obj_type[MAX_OBJS];
    uint8_t srv_obj_type[MAX_OBJS];
    struct channel c2s;
    struct channel s2c;
};

static volatile sig_atomic_t g_stop = 0;
static char g_mime_tag[MIME_TAG_LEN + 1];

static void on_signal(int sig) {
    (void)sig;
    g_stop = 1;
}

static uint32_t read_u32(const uint8_t *p) {
    uint32_t v;
    memcpy(&v, p, sizeof(v));
    return v;
}

static void write_u32(uint8_t *p, uint32_t v) {
    memcpy(p, &v, sizeof(v));
}

static void close_channel_fds(struct channel *ch) {
    for (size_t i = 0; i < ch->nfds; i++)
        close(ch->fds[i]);
    ch->nfds = 0;
}

static void conn_close(struct conn *c) {
    if (!c)
        return;
    close_channel_fds(&c->c2s);
    close_channel_fds(&c->s2c);
    if (c->cfd >= 0)
        close(c->cfd);
    if (c->sfd >= 0)
        close(c->sfd);
    free(c);
}

static int outbuf_append(struct channel *ch, const void *data, size_t n) {
    if (n > sizeof(ch->outbuf) - ch->outlen)
        return -1;
    memcpy(ch->outbuf + ch->outlen, data, n);
    ch->outlen += n;
    return 0;
}

static int process_raw(struct channel *ch) {
    if (ch->inlen == 0)
        return 0;
    if (outbuf_append(ch, ch->inbuf, ch->inlen) < 0)
        return -1;
    ch->inlen = 0;
    return 0;
}

static bool is_blocked_global(const char *iface) {
    return strcmp(iface, "zwp_primary_selection_device_manager_v1") == 0 ||
           strcmp(iface, "gtk_primary_selection_device_manager") == 0 ||
           strcmp(iface, "zwlr_data_control_manager_v1") == 0 ||
           strcmp(iface, "ext_data_control_manager_v1") == 0;
}

static int process_s2c(struct conn *c) {
    struct channel *ch = &c->s2c;
    if (c->raw_passthrough)
        return process_raw(ch);

    size_t off = 0;
    while (off + 8 <= ch->inlen) {
        uint8_t *msg = ch->inbuf + off;
        uint32_t sender = read_u32(msg);
        uint32_t size_op = read_u32(msg + 4);
        uint16_t op = (uint16_t)(size_op & 0xffffu);
        uint16_t sz = (uint16_t)(size_op >> 16);

        if (sz < 8 || (sz & 3u) != 0)
            return -1;
        if (off + sz > ch->inlen)
            break;

        bool replaced = false;

        /* wl_display.delete_id(id) */
        if (sender == 1 && op == 1 && sz == 12) {
            uint32_t del_id = read_u32(msg + 8);
            if (del_id < MAX_OBJS)
                c->obj_type[del_id] = OBJ_NONE;
        }
        /* wl_registry.global(name, interface, version) */
        else if (sender < MAX_OBJS && c->obj_type[sender] == OBJ_WL_REGISTRY &&
                 op == 0 && sz >= 20) {
            uint32_t slen = read_u32(msg + 12);
            uint32_t padded = (slen + 3u) & ~3u;
            if (slen >= 4 && 16u + padded + 4u == sz && msg[16u + slen - 1u] == '\0') {
                const char *iface = (const char *)(msg + 16);
                if (is_blocked_global(iface)) {
                    msg[16] = 'n';
                    msg[17] = 'o';
                    msg[18] = '_';
                }
            }
        }
        /* wl_data_device.data_offer(new_id id) */
        else if (sender < MAX_OBJS && c->obj_type[sender] == OBJ_WL_DATA_DEVICE &&
                 op == 0 && sz == 12) {
            uint32_t id = read_u32(msg + 8);
            if (id >= WL_SERVER_ID_START && (id - WL_SERVER_ID_START) < MAX_OBJS)
                c->srv_obj_type[id - WL_SERVER_ID_START] = SRV_OBJ_WL_DATA_OFFER;
        }
        /* wl_data_source events */
        else if (sender < MAX_OBJS && c->obj_type[sender] == OBJ_WL_DATA_SOURCE) {
            if (op == 0 && sz >= 12) {
                /* wl_data_source.target(string? mime_type) */
                uint32_t slen = read_u32(msg + 8);
                if (slen == 0 && sz == 12) {
                    /* NULL target: forward unchanged */
                } else {
                    uint32_t padded = (slen + 3u) & ~3u;
                    if (slen > MIME_TAG_LEN && slen <= 4000u + MIME_TAG_LEN &&
                        12u + padded == sz && msg[12u + slen - 1u] == '\0' &&
                        memcmp(msg + 12, g_mime_tag, MIME_TAG_LEN) == 0) {
                        uint32_t new_slen = slen - MIME_TAG_LEN;
                        uint32_t new_padded = (new_slen + 3u) & ~3u;
                        uint32_t new_sz = 12u + new_padded;
                        uint8_t pkt[4096];
                        write_u32(pkt + 0, sender);
                        write_u32(pkt + 4, (new_sz << 16) | 0u);
                        write_u32(pkt + 8, new_slen);
                        memset(pkt + 12, 0, new_padded);
                        memcpy(pkt + 12, msg + 12 + MIME_TAG_LEN, new_slen);
                        if (outbuf_append(ch, pkt, new_sz) < 0)
                            return -1;
                        replaced = true;
                    } else {
                        uint8_t pkt[12];
                        write_u32(pkt + 0, sender);
                        write_u32(pkt + 4, (12u << 16) | 0u);
                        write_u32(pkt + 8, 0u);
                        if (outbuf_append(ch, pkt, sizeof(pkt)) < 0)
                            return -1;
                        replaced = true;
                    }
                }
            } else if (op == 1 && sz >= 16) {
                /* wl_data_source.send(string mime_type, fd fd): scrub mime, keep FD aligned */
                uint32_t slen = read_u32(msg + 8);
                uint32_t padded = (slen + 3u) & ~3u;
                if (slen > 1 && 12u + padded == sz) {
                    memset(msg + 12, 'x', slen - 1);
                    msg[12 + slen - 1] = '\0';
                }
            }
        }
        /* wl_data_offer events (server-allocated IDs >= WL_SERVER_ID_START) */
        else if (sender >= WL_SERVER_ID_START &&
                 (sender - WL_SERVER_ID_START) < MAX_OBJS &&
                 c->srv_obj_type[sender - WL_SERVER_ID_START] == SRV_OBJ_WL_DATA_OFFER) {
            if (op == 0 && sz >= 16) {
                /* wl_data_offer.offer(string mime_type) */
                uint32_t slen = read_u32(msg + 8);
                uint32_t padded = (slen + 3u) & ~3u;
                if (slen > MIME_TAG_LEN && slen <= 4000u + MIME_TAG_LEN &&
                    12u + padded == sz && msg[12u + slen - 1u] == '\0' &&
                    memcmp(msg + 12, g_mime_tag, MIME_TAG_LEN) == 0) {
                    uint32_t new_slen = slen - MIME_TAG_LEN;
                    uint32_t new_padded = (new_slen + 3u) & ~3u;
                    uint32_t new_sz = 12u + new_padded;
                    uint8_t pkt[4096];
                    write_u32(pkt + 0, sender);
                    write_u32(pkt + 4, (new_sz << 16) | 0u);
                    write_u32(pkt + 8, new_slen);
                    memset(pkt + 12, 0, new_padded);
                    memcpy(pkt + 12, msg + 12 + MIME_TAG_LEN, new_slen);
                    if (outbuf_append(ch, pkt, new_sz) < 0)
                        return -1;
                    replaced = true;
                } else {
                    /* Drop host MIME offers */
                    replaced = true;
                }
            }
        }

        if (!replaced && outbuf_append(ch, msg, sz) < 0)
            return -1;
        off += sz;
    }

    if (off > 0) {
        memmove(ch->inbuf, ch->inbuf + off, ch->inlen - off);
        ch->inlen -= off;
    }
    return 0;
}

static int process_c2s(struct conn *c) {
    struct channel *ch = &c->c2s;
    if (c->raw_passthrough)
        return process_raw(ch);

    size_t off = 0;
    while (off + 8 <= ch->inlen) {
        uint8_t *msg = ch->inbuf + off;
        uint32_t sender = read_u32(msg);
        uint32_t size_op = read_u32(msg + 4);
        uint16_t op = (uint16_t)(size_op & 0xffffu);
        uint16_t sz = (uint16_t)(size_op >> 16);

        if (sz < 8 || (sz & 3u) != 0)
            return -1;
        if (off + sz > ch->inlen)
            break;

        bool replaced = false;

        /* wl_display.get_registry(registry) */
        if (sender == 1 && op == 1 && sz == 12) {
            uint32_t reg_id = read_u32(msg + 8);
            if (reg_id < MAX_OBJS)
                c->obj_type[reg_id] = OBJ_WL_REGISTRY;
        }
        /* wl_registry.bind(name, interface, version, new_id) */
        else if (sender < MAX_OBJS && c->obj_type[sender] == OBJ_WL_REGISTRY &&
                 op == 0 && sz >= 24) {
            uint32_t slen = read_u32(msg + 12);
            uint32_t padded = (slen + 3u) & ~3u;
            if (slen > 0 && 16u + padded + 8u == sz && msg[16u + slen - 1u] == '\0') {
                const char *iface = (const char *)(msg + 16);
                uint32_t new_id = read_u32(msg + 16u + padded + 4u);
                if (slen >= 4 && is_blocked_global(iface)) {
                    msg[16] = 'n';
                    msg[17] = 'o';
                    msg[18] = '_';
                } else if (strcmp(iface, "xdg_wm_base") == 0 && new_id < MAX_OBJS) {
                    c->obj_type[new_id] = OBJ_XDG_WM_BASE;
                } else if (strcmp(iface, "wl_data_device_manager") == 0 && new_id < MAX_OBJS) {
                    c->obj_type[new_id] = OBJ_WL_DATA_DEVICE_MANAGER;
                }
            }
        }
        /* xdg_wm_base */
        else if (sender < MAX_OBJS && c->obj_type[sender] == OBJ_XDG_WM_BASE) {
            if (op == 0) {
                c->obj_type[sender] = OBJ_NONE;
            } else if (op == 2 && sz == 16) {
                uint32_t xsurf_id = read_u32(msg + 8);
                if (xsurf_id < MAX_OBJS)
                    c->obj_type[xsurf_id] = OBJ_XDG_SURFACE;
            }
        }
        /* xdg_surface */
        else if (sender < MAX_OBJS && c->obj_type[sender] == OBJ_XDG_SURFACE) {
            if (op == 0) {
                c->obj_type[sender] = OBJ_NONE;
            } else if (op == 1 && sz == 12) {
                uint32_t top_id = read_u32(msg + 8);
                if (top_id < MAX_OBJS)
                    c->obj_type[top_id] = OBJ_XDG_TOPLEVEL;
            }
        }
        /* xdg_toplevel */
        else if (sender < MAX_OBJS && c->obj_type[sender] == OBJ_XDG_TOPLEVEL) {
            if (op == 0) {
                c->obj_type[sender] = OBJ_NONE;
            } else if (op == 2) {
                /* Rewrite xdg_toplevel.set_title to static "Brave Origin" (28 bytes). */
                uint8_t pkt[28];
                memset(pkt, 0, sizeof(pkt));
                write_u32(pkt + 0, sender);
                write_u32(pkt + 4, (28u << 16) | 2u);
                write_u32(pkt + 8, 13u);
                memcpy(pkt + 12, "Brave Origin", 13);
                if (outbuf_append(ch, pkt, sizeof(pkt)) < 0)
                    return -1;
                replaced = true;
            }
        }
        /* wl_data_device_manager */
        else if (sender < MAX_OBJS && c->obj_type[sender] == OBJ_WL_DATA_DEVICE_MANAGER) {
            if (op == 0 && sz == 12) {
                /* create_data_source(new_id id) */
                uint32_t id = read_u32(msg + 8);
                if (id < MAX_OBJS)
                    c->obj_type[id] = OBJ_WL_DATA_SOURCE;
            } else if (op == 1 && sz == 16) {
                /* get_data_device(new_id id, object seat) */
                uint32_t id = read_u32(msg + 8);
                if (id < MAX_OBJS)
                    c->obj_type[id] = OBJ_WL_DATA_DEVICE;
            }
        }
        /* wl_data_device */
        else if (sender < MAX_OBJS && c->obj_type[sender] == OBJ_WL_DATA_DEVICE) {
            if (op == 1 && sz == 16) {
                /* Drop set_selection(source, serial) so host clipboard is never modified. */
                replaced = true;
            }
        }
        /* wl_data_source */
        else if (sender < MAX_OBJS && c->obj_type[sender] == OBJ_WL_DATA_SOURCE) {
            if (op == 0 && sz >= 16) {
                /* offer(string mime_type): prefix with per-process random tag */
                uint32_t slen = read_u32(msg + 8);
                uint32_t padded = (slen + 3u) & ~3u;
                if (slen > 0 && slen <= 4000u && 12u + padded == sz &&
                    msg[12u + slen - 1u] == '\0') {
                    uint32_t new_slen = slen + MIME_TAG_LEN;
                    uint32_t new_padded = (new_slen + 3u) & ~3u;
                    uint32_t new_sz = 12u + new_padded;
                    uint8_t pkt[4096];
                    write_u32(pkt + 0, sender);
                    write_u32(pkt + 4, (new_sz << 16) | 0u);
                    write_u32(pkt + 8, new_slen);
                    memset(pkt + 12, 0, new_padded);
                    memcpy(pkt + 12, g_mime_tag, MIME_TAG_LEN);
                    memcpy(pkt + 12 + MIME_TAG_LEN, msg + 12, slen);
                    if (outbuf_append(ch, pkt, new_sz) < 0)
                        return -1;
                }
                replaced = true;
            }
        }
        /* wl_data_offer (server-allocated IDs >= WL_SERVER_ID_START) */
        else if (sender >= WL_SERVER_ID_START &&
                 (sender - WL_SERVER_ID_START) < MAX_OBJS &&
                 c->srv_obj_type[sender - WL_SERVER_ID_START] == SRV_OBJ_WL_DATA_OFFER) {
            if (op == 0 && sz >= 16) {
                /* accept(uint serial, string? mime_type) */
                uint32_t serial = read_u32(msg + 8);
                uint32_t slen = read_u32(msg + 12);
                if (slen == 0 && sz == 16) {
                    /* NULL mime_type: forward unchanged */
                } else if (slen > 0 && slen <= 4000u) {
                    uint32_t padded = (slen + 3u) & ~3u;
                    if (16u + padded == sz && msg[16u + slen - 1u] == '\0') {
                        uint32_t new_slen = slen + MIME_TAG_LEN;
                        uint32_t new_padded = (new_slen + 3u) & ~3u;
                        uint32_t new_sz = 16u + new_padded;
                        uint8_t pkt[4096];
                        write_u32(pkt + 0, sender);
                        write_u32(pkt + 4, (new_sz << 16) | 0u);
                        write_u32(pkt + 8, serial);
                        write_u32(pkt + 12, new_slen);
                        memset(pkt + 16, 0, new_padded);
                        memcpy(pkt + 16, g_mime_tag, MIME_TAG_LEN);
                        memcpy(pkt + 16 + MIME_TAG_LEN, msg + 16, slen);
                        if (outbuf_append(ch, pkt, new_sz) < 0)
                            return -1;
                    }
                    replaced = true;
                } else {
                    replaced = true;
                }
            } else if (op == 1 && sz >= 16) {
                /* receive(string mime_type, fd fd): scrub mime, keep FD aligned */
                uint32_t slen = read_u32(msg + 8);
                uint32_t padded = (slen + 3u) & ~3u;
                if (slen > 1 && 12u + padded == sz) {
                    memset(msg + 12, 'x', slen - 1);
                    msg[12 + slen - 1] = '\0';
                }
            } else if (op == 2 && sz == 8) {
                /* destroy() */
                c->srv_obj_type[sender - WL_SERVER_ID_START] = SRV_OBJ_NONE;
            }
        }

        if (!replaced && outbuf_append(ch, msg, sz) < 0)
            return -1;
        off += sz;
    }

    if (off > 0) {
        memmove(ch->inbuf, ch->inbuf + off, ch->inlen - off);
        ch->inlen -= off;
    }
    return 0;
}

static int recv_channel(int rfd, struct channel *ch) {
    size_t avail = sizeof(ch->inbuf) - ch->inlen;
    if (avail == 0)
        return 0;

    struct iovec iov = {
        .iov_base = ch->inbuf + ch->inlen,
        .iov_len = avail,
    };
    union {
        char buf[CMSG_SPACE(sizeof(int) * 64)];
        struct cmsghdr align;
    } ctrl;

    struct msghdr msg;
    memset(&msg, 0, sizeof(msg));
    msg.msg_iov = &iov;
    msg.msg_iovlen = 1;
    msg.msg_control = ctrl.buf;
    msg.msg_controllen = sizeof(ctrl.buf);

    ssize_t n = recvmsg(rfd, &msg, MSG_CMSG_CLOEXEC);
    if (n < 0) {
        if (errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR)
            return 0;
        return -1;
    }
    if (n == 0) {
        ch->eof = true;
        return 0;
    }
    if (msg.msg_flags & MSG_CTRUNC) {
        for (struct cmsghdr *cm = CMSG_FIRSTHDR(&msg); cm; cm = CMSG_NXTHDR(&msg, cm)) {
            if (cm->cmsg_level == SOL_SOCKET && cm->cmsg_type == SCM_RIGHTS) {
                size_t cnt = (cm->cmsg_len - CMSG_LEN(0)) / sizeof(int);
                int *rfds = (int *)CMSG_DATA(cm);
                for (size_t i = 0; i < cnt; i++)
                    close(rfds[i]);
            }
        }
        return -1;
    }

    ch->inlen += (size_t)n;

    for (struct cmsghdr *cm = CMSG_FIRSTHDR(&msg); cm; cm = CMSG_NXTHDR(&msg, cm)) {
        if (cm->cmsg_level == SOL_SOCKET && cm->cmsg_type == SCM_RIGHTS) {
            size_t cnt = (cm->cmsg_len - CMSG_LEN(0)) / sizeof(int);
            int *rfds = (int *)CMSG_DATA(cm);
            if (ch->nfds + cnt > MAX_FDS) {
                for (size_t i = 0; i < cnt; i++)
                    close(rfds[i]);
                return -1;
            }
            memcpy(ch->fds + ch->nfds, rfds, cnt * sizeof(int));
            ch->nfds += cnt;
        }
    }
    return 0;
}

static int flush_channel(int wfd, struct channel *ch) {
    while (ch->outlen > 0) {
        struct iovec iov = {
            .iov_base = ch->outbuf,
            .iov_len = ch->outlen,
        };
        union {
            char buf[CMSG_SPACE(sizeof(int) * MAX_SEND_FDS)];
            struct cmsghdr align;
        } ctrl;

        struct msghdr msg;
        memset(&msg, 0, sizeof(msg));
        msg.msg_iov = &iov;
        msg.msg_iovlen = 1;

        size_t send_fds = ch->nfds < MAX_SEND_FDS ? ch->nfds : MAX_SEND_FDS;
        if (send_fds > 0) {
            memset(&ctrl, 0, sizeof(ctrl));
            msg.msg_control = ctrl.buf;
            msg.msg_controllen = CMSG_SPACE(sizeof(int) * send_fds);
            struct cmsghdr *cm = CMSG_FIRSTHDR(&msg);
            cm->cmsg_level = SOL_SOCKET;
            cm->cmsg_type = SCM_RIGHTS;
            cm->cmsg_len = CMSG_LEN(sizeof(int) * send_fds);
            memcpy(CMSG_DATA(cm), ch->fds, sizeof(int) * send_fds);
            if (ch->nfds > send_fds && ch->outlen > 1)
                iov.iov_len = 1;
        }

        ssize_t n = sendmsg(wfd, &msg, MSG_NOSIGNAL);
        if (n < 0) {
            if (errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR)
                return 0;
            return -1;
        }
        if (n == 0)
            return -1;

        if (send_fds > 0) {
            for (size_t i = 0; i < send_fds; i++)
                close(ch->fds[i]);
            memmove(ch->fds, ch->fds + send_fds, (ch->nfds - send_fds) * sizeof(int));
            ch->nfds -= send_fds;
        }

        memmove(ch->outbuf, ch->outbuf + n, ch->outlen - (size_t)n);
        ch->outlen -= (size_t)n;
    }
    return 0;
}

static int connect_unix(const char *path) {
    struct sockaddr_un addr;
    memset(&addr, 0, sizeof(addr));
    if (strlen(path) >= sizeof(addr.sun_path))
        return -1;
    addr.sun_family = AF_UNIX;
    memcpy(addr.sun_path, path, strlen(path) + 1);

    int fd = socket(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC | SOCK_NONBLOCK, 0);
    if (fd < 0)
        return -1;
    if (connect(fd, (struct sockaddr *)&addr, sizeof(addr)) < 0 && errno != EINPROGRESS) {
        close(fd);
        return -1;
    }
    return fd;
}

static int listen_unix(const char *listen_path) {
    char tmp_path[PATH_MAX];
    int written = snprintf(tmp_path, sizeof(tmp_path), "%s.tmp", listen_path);
    if (written < 0 || (size_t)written >= sizeof(tmp_path)) {
        fprintf(stderr, "wayland-guard: tmp socket path too long\n");
        return -1;
    }

    struct sockaddr_un laddr;
    memset(&laddr, 0, sizeof(laddr));
    if (strlen(tmp_path) >= sizeof(laddr.sun_path)) {
        fprintf(stderr, "wayland-guard: tmp socket path exceeds sun_path\n");
        return -1;
    }
    laddr.sun_family = AF_UNIX;
    memcpy(laddr.sun_path, tmp_path, strlen(tmp_path) + 1);

    unlink(tmp_path);
    unlink(listen_path);

    int lfd = socket(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC | SOCK_NONBLOCK, 0);
    if (lfd < 0) {
        perror("wayland-guard: socket");
        return -1;
    }
    if (bind(lfd, (struct sockaddr *)&laddr, sizeof(laddr)) < 0) {
        perror("wayland-guard: bind");
        close(lfd);
        return -1;
    }
    if (chmod(tmp_path, 0666) < 0 || listen(lfd, 32) < 0) {
        perror("wayland-guard: listen");
        unlink(tmp_path);
        close(lfd);
        return -1;
    }
    if (rename(tmp_path, listen_path) < 0) {
        perror("wayland-guard: rename");
        unlink(tmp_path);
        close(lfd);
        return -1;
    }
    return lfd;
}

static void accept_loop(int lfd, const char *upstream_path, bool raw_passthrough,
                        struct conn **conns) {
    for (;;) {
        int cfd = accept4(lfd, NULL, NULL, SOCK_CLOEXEC | SOCK_NONBLOCK);
        if (cfd < 0)
            break;
        int slot = -1;
        for (int i = 0; i < MAX_CONNS; i++) {
            if (!conns[i]) {
                slot = i;
                break;
            }
        }
        if (slot < 0) {
            close(cfd);
            continue;
        }
        int sfd = connect_unix(upstream_path);
        if (sfd < 0) {
            close(cfd);
            continue;
        }
        struct conn *c = calloc(1, sizeof(*c));
        if (!c) {
            close(cfd);
            close(sfd);
            continue;
        }
        c->cfd = cfd;
        c->sfd = sfd;
        c->raw_passthrough = raw_passthrough;
        conns[slot] = c;
    }
}

int main(int argc, char **argv) {
    if (argc != 3 && argc != 5) {
        fprintf(stderr, "usage: %s <wl_upstream> <wl_listen> [<pulse_upstream> <pulse_listen>]\n", argv[0]);
        return 64;
    }

    if (prctl(PR_SET_PDEATHSIG, SIGTERM) < 0 || getppid() == 1)
        return 1;

    uint64_t rnd = 0;
    if (getrandom(&rnd, sizeof(rnd), 0) != (ssize_t)sizeof(rnd)) {
        perror("wayland-guard: getrandom");
        return 1;
    }
    snprintf(g_mime_tag, sizeof(g_mime_tag), "x-pvpn-%016llx-", (unsigned long long)rnd);

    char wl_upstream[PATH_MAX];
    char wl_listen[PATH_MAX];
    char pulse_upstream[PATH_MAX] = "";
    char pulse_listen[PATH_MAX] = "";
    bool has_pulse = (argc == 5);

    if (strlen(argv[1]) >= sizeof(wl_upstream) || strlen(argv[2]) >= sizeof(wl_listen)) {
        fprintf(stderr, "wayland-guard: socket path too long\n");
        return 64;
    }
    strcpy(wl_upstream, argv[1]);
    strcpy(wl_listen, argv[2]);
    memset(argv[1], 'x', strlen(argv[1]));

    if (has_pulse) {
        if (strlen(argv[3]) >= sizeof(pulse_upstream) || strlen(argv[4]) >= sizeof(pulse_listen)) {
            fprintf(stderr, "wayland-guard: pulse socket path too long\n");
            return 64;
        }
        strcpy(pulse_upstream, argv[3]);
        strcpy(pulse_listen, argv[4]);
        memset(argv[3], 'x', strlen(argv[3]));
    }

    signal(SIGPIPE, SIG_IGN);
    struct sigaction sa;
    memset(&sa, 0, sizeof(sa));
    sa.sa_handler = on_signal;
    sigaction(SIGTERM, &sa, NULL);
    sigaction(SIGINT, &sa, NULL);

    umask(0077);
    int lfd_wl = listen_unix(wl_listen);
    if (lfd_wl < 0)
        return 1;

    int lfd_pulse = -1;
    if (has_pulse) {
        lfd_pulse = listen_unix(pulse_listen);
        if (lfd_pulse < 0) {
            close(lfd_wl);
            unlink(wl_listen);
            return 1;
        }
    }

    struct conn *conns[MAX_CONNS];
    memset(conns, 0, sizeof(conns));

    while (!g_stop) {
        struct pollfd pfds[2 + MAX_CONNS * 2];
        int map_idx[2 + MAX_CONNS * 2];
        bool map_is_server[2 + MAX_CONNS * 2];
        nfds_t nfds = 0;

        pfds[nfds].fd = lfd_wl;
        pfds[nfds].events = POLLIN;
        pfds[nfds].revents = 0;
        map_idx[nfds] = -1;
        map_is_server[nfds] = false;
        nfds++;

        if (lfd_pulse >= 0) {
            pfds[nfds].fd = lfd_pulse;
            pfds[nfds].events = POLLIN;
            pfds[nfds].revents = 0;
            map_idx[nfds] = -2;
            map_is_server[nfds] = false;
            nfds++;
        }

        for (int i = 0; i < MAX_CONNS; i++) {
            struct conn *c = conns[i];
            if (!c)
                continue;

            short cevents = 0;
            if (!c->c2s.eof && c->c2s.outlen <= OUTBUF_SIZE - (INBUF_SIZE * 3) && c->c2s.nfds <= 192)
                cevents |= POLLIN;
            if (c->s2c.outlen > 0)
                cevents |= POLLOUT;
            pfds[nfds].fd = c->cfd;
            pfds[nfds].events = cevents;
            pfds[nfds].revents = 0;
            map_idx[nfds] = i;
            map_is_server[nfds] = false;
            nfds++;

            short sevents = 0;
            if (!c->s2c.eof && c->s2c.outlen <= OUTBUF_SIZE - (INBUF_SIZE * 3) && c->s2c.nfds <= 192)
                sevents |= POLLIN;
            if (c->c2s.outlen > 0)
                sevents |= POLLOUT;
            pfds[nfds].fd = c->sfd;
            pfds[nfds].events = sevents;
            pfds[nfds].revents = 0;
            map_idx[nfds] = i;
            map_is_server[nfds] = true;
            nfds++;
        }

        int ready = poll(pfds, nfds, 1000);
        if (ready < 0) {
            if (errno == EINTR)
                continue;
            break;
        }
        if (ready == 0)
            continue;

        for (nfds_t p = 0; p < nfds; p++) {
            short rev = pfds[p].revents;
            if (rev == 0)
                continue;

            int idx = map_idx[p];
            if (idx == -1) {
                if (rev & POLLIN)
                    accept_loop(lfd_wl, wl_upstream, false, conns);
                continue;
            }
            if (idx == -2) {
                if (rev & POLLIN)
                    accept_loop(lfd_pulse, pulse_upstream, true, conns);
                continue;
            }

            struct conn *c = conns[idx];
            if (!c)
                continue;

            bool drop = false;
            if (!map_is_server[p]) {
                if (rev & (POLLIN | POLLHUP | POLLERR)) {
                    if (recv_channel(c->cfd, &c->c2s) < 0 || process_c2s(c) < 0)
                        drop = true;
                }
                if (!drop && (rev & POLLOUT)) {
                    if (flush_channel(c->cfd, &c->s2c) < 0)
                        drop = true;
                }
                if (!drop && c->c2s.outlen > 0) {
                    if (flush_channel(c->sfd, &c->c2s) < 0)
                        drop = true;
                }
            } else {
                if (rev & (POLLIN | POLLHUP | POLLERR)) {
                    if (recv_channel(c->sfd, &c->s2c) < 0 || process_s2c(c) < 0)
                        drop = true;
                }
                if (!drop && (rev & POLLOUT)) {
                    if (flush_channel(c->sfd, &c->c2s) < 0)
                        drop = true;
                }
                if (!drop && c->s2c.outlen > 0) {
                    if (flush_channel(c->cfd, &c->s2c) < 0)
                        drop = true;
                }
            }

            if (drop || (c->c2s.eof && c->c2s.outlen == 0) ||
                (c->s2c.eof && c->s2c.outlen == 0)) {
                conn_close(c);
                conns[idx] = NULL;
            }
        }
    }

    for (int i = 0; i < MAX_CONNS; i++)
        conn_close(conns[i]);
    close(lfd_wl);
    unlink(wl_listen);
    if (lfd_pulse >= 0) {
        close(lfd_pulse);
        unlink(pulse_listen);
    }
    return 0;
}
