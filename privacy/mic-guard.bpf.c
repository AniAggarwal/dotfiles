// SPDX-License-Identifier: GPL-2.0
// BPF LSM programs loaded by privacy-mic.service while the microphone switch is off.
//   mic_guard_recvmsg   no one receives audio from a Bluetooth SCO (HFP/HSP) or ISO (LE Audio)
//                       socket, including sockets opened before the switch went off; sending
//                       (playback) and the error queue (transmit timestamps) are untouched
//   mic_guard_ioctl     no one sends raw HDA codec verbs through an ALSA hwdep node, which could
//                       unmute a capture amplifier behind the mixer switch mic-lock holds off
// Build: clang -O2 -g -target bpf -D__TARGET_ARCH_x86 -c mic-guard.bpf.c -o mic-guard.bpf.o
// Only the fields read here are declared; libbpf relocates them against the running kernel.
#include <linux/bpf.h>
#include <bpf/bpf_helpers.h>
#include <bpf/bpf_tracing.h>

#define EPERM 1
#define AF_BLUETOOTH 31
#define BTPROTO_SCO 2
#define BTPROTO_ISO 8
#define MSG_ERRQUEUE 0x2000
#define S_IFMT 00170000
#define S_IFCHR 0020000
#define MINORBITS 20
#define SND_MAJOR 116
// HDA_IOCTL_VERB_WRITE, _IOWR('H', 0x11, struct hda_verb_ioctl) in sound/hda_hwdep.h.
#define HDA_IOCTL_VERB_WRITE 0xc0084811

struct sock_common {
    unsigned short skc_family;
} __attribute__((preserve_access_index));

struct sock {
    struct sock_common __sk_common;
    __u16 sk_protocol;
} __attribute__((preserve_access_index));

struct socket {
    struct sock *sk;
} __attribute__((preserve_access_index));

struct msghdr;

struct inode {
    unsigned short i_mode;
    __u32 i_rdev;
} __attribute__((preserve_access_index));

struct file {
    struct inode *f_inode;
} __attribute__((preserve_access_index));

char LICENSE[] SEC("license") = "GPL";

SEC("lsm/socket_recvmsg")
int BPF_PROG(mic_guard_recvmsg, struct socket *sock, struct msghdr *msg, int size, int flags, int ret)
{
    struct sock *sk;

    if (ret)
        return ret;
    if (flags & MSG_ERRQUEUE)
        return 0;
    sk = sock->sk;
    if (!sk || sk->__sk_common.skc_family != AF_BLUETOOTH)
        return 0;
    if (sk->sk_protocol != BTPROTO_SCO && sk->sk_protocol != BTPROTO_ISO)
        return 0;
    return -EPERM;
}

static int verb_write(struct file *file, unsigned int cmd)
{
    struct inode *inode = file->f_inode;

    if (cmd != HDA_IOCTL_VERB_WRITE || !inode)
        return 0;
    if ((inode->i_mode & S_IFMT) != S_IFCHR || (inode->i_rdev >> MINORBITS) != SND_MAJOR)
        return 0;
    return -EPERM;
}

SEC("lsm/file_ioctl")
int BPF_PROG(mic_guard_ioctl, struct file *file, unsigned int cmd, unsigned long arg, int ret)
{
    if (ret)
        return ret;
    return verb_write(file, cmd);
}

SEC("lsm/file_ioctl_compat")
int BPF_PROG(mic_guard_ioctl_compat, struct file *file, unsigned int cmd, unsigned long arg, int ret)
{
    if (ret)
        return ret;
    return verb_write(file, cmd);
}
