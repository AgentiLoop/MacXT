/*
 * SharedClipboard.app: what is copied on the Mac can be pasted in NeXTSTEP, and the other way
 * round. By Todd Bruss. Copyright (c) 2026 AgentiLoop.ai. MIT License: see LICENSE.txt.
 *
 * Started from the Workspace it asks whether to turn that on or off. On, it copies itself to
 * ~/.MacXTClipboard, from where it runs without a window, now and after each login: loginwindow
 * starts the script "login" there in place of the Workspace Manager (loginwindow(8), the default
 * "Workspace"), which starts this program with -serve and then the Workspace Manager itself.
 *
 * With -serve it connects to MacXT and does nothing until it is told to:
 *	the Mac says	"MacXTclp" first; then 'P' and items: put them on the pasteboard;
 *			'G': say what was copied; 'Q': end, another one has taken over
 *	it answers	'H' 1 first; to 'P': 'K', it has them; to 'G': 'C' and items, or 'N': nothing new
 * An item is a letter (T text, R Rich Text, I a TIFF picture), its length in 4 bytes, and itself;
 * the letter E ends them.
 *
 * Built with:
 *	cc -O -Wall -sectcreate __ICON __header SharedClipboard.iconheader \
 *	   -sectcreate __ICON app SharedClipboard.tiff -segprot __ICON r r \
 *	   -o SharedClipboard.app/SharedClipboard SharedClipboard.m -lNeXT_s -lsys_s
 */
#import <appkit/appkit.h>
#import <defaults/defaults.h>
#import <libc.h>
#import <stdio.h>
#import <stdlib.h>
#import <string.h>
#import <signal.h>
#import <errno.h>
#import <sys/types.h>
#import <sys/file.h>
#import <sys/param.h>
#import <sys/stat.h>
#import <sys/socket.h>
#import <sys/ioctl.h>
#import <netinet/in.h>
#import <arpa/inet.h>

#define PORT 3336
#define KINDS 3
#define LARGEST (16 * 1024 * 1024)
#define TITLE "Shared Clipboard"
#define WORKSPACE "/usr/lib/NextStep/Workspace.app/Workspace"

static const char letters[KINDS] = { 'R', 'I', 'T' };   /* the richest first */
static const char *kinds[KINDS];
static int lastCount = -1;      /* the pasteboard as the Mac has it */

/* The connection */

static int sendAll(int s, const char *bytes, int length)
{
    int n;

    while (length > 0) {
        n = write(s, bytes, length);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) return 0;
        bytes += n;
        length -= n;
    }
    return 1;
}

static int readAll(int s, char *bytes, int length)
{
    int n;

    while (length > 0) {
        n = read(s, bytes, length);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) return 0;
        bytes += n;
        length -= n;
    }
    return 1;
}

static int sendCopied(int s)
{
    Pasteboard *board = [Pasteboard new];
    const NXAtom *types;
    char head[5], *data;
    int count, kind, length, ok;

    count = [board changeCount];
    if (!board || count == lastCount) return sendAll(s, "N", 1);
    types = [board types];
    if (!sendAll(s, "C", 1)) return 0;
    for (kind = 0; kind < KINDS; kind++) {
        const NXAtom *type = types;

        while (type && *type && strcmp(*type, kinds[kind])) type++;
        if (!type || !*type) continue;
        data = NULL;
        length = 0;
        if (![board readType:kinds[kind] data:&data length:&length] || !data) continue;
        ok = 1;
        if (length > 0 && length <= LARGEST) {
            head[0] = letters[kind];
            head[1] = length >> 24;
            head[2] = length >> 16;
            head[3] = length >> 8;
            head[4] = length;
            ok = sendAll(s, head, 5) && sendAll(s, data, length);
        }
        [board deallocatePasteboardData:data length:length];
        if (!ok) return 0;
    }
    lastCount = count;
    return sendAll(s, "E", 1);
}

static int takeItems(int s)
{
    Pasteboard *board = [Pasteboard new];
    const char *found[KINDS];
    unsigned char head[4];
    char *data[KINDS], letter;
    int lengths[KINDS], total = 0, kind, ok = 0, i;

    for (;;) {
        if (!readAll(s, &letter, 1)) break;
        if (letter == 'E') {
            ok = 1;
            break;
        }
        for (kind = 0; kind < KINDS && letters[kind] != letter; kind++) ;
        if (kind == KINDS || total == KINDS || !readAll(s, (char *)head, 4)) break;
        lengths[total] = head[0] << 24 | head[1] << 16 | head[2] << 8 | head[3];
        if (lengths[total] <= 0 || lengths[total] > LARGEST || !(data[total] = malloc(lengths[total]))) break;
        found[total] = kinds[kind];
        total++;
        if (!readAll(s, data[total - 1], lengths[total - 1])) break;
    }
    if (ok && total && board) {
        [board declareTypes:found num:total owner:nil];
        for (i = 0; i < total; i++) [board writeType:found[i] data:data[i] length:lengths[i]];
        lastCount = [board changeCount];
    }
    for (i = 0; i < total; i++) free(data[i]);
    return ok;
}

static void serve(void)
{
    struct sockaddr_in address;
    char greeting[8], letter;
    int s, ok;

    signal(SIGHUP, SIG_IGN);
    signal(SIGPIPE, SIG_IGN);
    kinds[0] = NXRTFPboardType;
    kinds[1] = NXTIFFPboardType;
    kinds[2] = NXAsciiPboardType;
    for (;;) {
        bzero((char *)&address, sizeof address);
        address.sin_family = AF_INET;
        address.sin_port = htons(PORT);
        address.sin_addr.s_addr = inet_addr("10.7.4.1");
        s = socket(AF_INET, SOCK_STREAM, 0);
        if (s >= 0 && !connect(s, (struct sockaddr *)&address, sizeof address)
            && readAll(s, greeting, 8) && !strncmp(greeting, "MacXTclp", 8) && sendAll(s, "H\1", 2))
            while (readAll(s, &letter, 1)) {
                if (letter == 'Q') exit(0);
                ok = 0;
                NX_DURING
                    if (letter == 'G') ok = sendCopied(s);
                    else if (letter == 'P') ok = takeItems(s) && sendAll(s, "K", 1);
                NX_HANDLER
                    ok = 0;
                NX_ENDHANDLER
                if (!ok) break;
            }
        if (s >= 0) close(s);
        sleep(30);
    }
}

/* Turning it on and off */

static char folder[MAXPATHLEN + 1], program[MAXPATHLEN + 32], script[MAXPATHLEN + 32];

static int copySelf(void)
{
    char buffer[8192], fresh[MAXPATHLEN + 32];
    int in, out, n, ok = 1;

    sprintf(fresh, "%s/new", folder);
    in = open(NXArgv[0], O_RDONLY, 0);
    if (in < 0) return 0;
    out = open(fresh, O_WRONLY | O_CREAT | O_TRUNC, 0755);
    if (out < 0) {
        close(in);
        return 0;
    }
    while ((n = read(in, buffer, sizeof buffer)) > 0) if (write(out, buffer, n) != n) ok = 0;
    if (n < 0 || close(out)) ok = 0;
    close(in);
    /* one that runs keeps the file it has */
    return ok && !chmod(fresh, 0755) && !rename(fresh, program);
}

static int writeScript(void)
{
    FILE *file = fopen(script, "w");

    if (!file) return 0;
    fprintf(file, "#!/bin/sh\n"
            "# loginwindow starts this in place of the Workspace Manager, which follows at once.\n"
            "# Workspace must survive hangup long enough to return its shutdown exit code.\n"
            "trap '' 1\n"
            "\"%s\" -serve < /dev/null > /dev/null 2>&1 &\n"
            "exec %s ${1+\"$@\"}\n", program, WORKSPACE);
    return !fclose(file) && !chmod(script, 0755);
}

static void startServing(void)
{
    int fd;

    if (fork()) return;
    if ((fd = open("/dev/tty", O_RDWR, 0)) >= 0) {
        ioctl(fd, TIOCNOTTY, 0);
        close(fd);
    }
    for (fd = getdtablesize(); fd >= 0; fd--) close(fd);
    open("/dev/null", O_RDWR, 0);
    dup(0);
    dup(0);
    execl(program, program, "-serve", (char *)0);
    _exit(1);
}

static void turnOn(void)
{
    const char *starts = NXReadDefault("loginwindow", "Workspace");
    int taken = starts && *starts && strcmp(starts, script);

    mkdir(folder, 0755);
    if (!copySelf() || !writeScript()) {
        NXRunAlertPanel(TITLE, "Could not write to %s.", "OK", NULL, NULL, folder);
        return;
    }
    if (!taken) taken = !NXWriteDefault("loginwindow", "Workspace", script);
    startServing();
    if (taken)
        NXRunAlertPanel(TITLE, "It is on until you log out. It cannot start at login, because another program already takes the Workspace Manager's place there.",
                        "OK", NULL, NULL);
    else
        NXRunAlertPanel(TITLE, "It is on, now and after each login. You can eject the disk.", "OK", NULL, NULL);
}

static void turnOff(void)
{
    const char *starts = NXReadDefault("loginwindow", "Workspace");
    struct sockaddr_in address;
    int s;

    if (starts && !strcmp(starts, script)) NXRemoveDefault("loginwindow", "Workspace");
    unlink(program);
    unlink(script);
    rmdir(folder);
    /* The one that runs ends when another takes over; this one goes at once. */
    bzero((char *)&address, sizeof address);
    address.sin_family = AF_INET;
    address.sin_port = htons(PORT);
    address.sin_addr.s_addr = inet_addr("10.7.4.1");
    s = socket(AF_INET, SOCK_STREAM, 0);
    if (s >= 0) {
        if (!connect(s, (struct sockaddr *)&address, sizeof address)) sendAll(s, "H\1", 2);
        sleep(1);
        close(s);
    }
    NXRunAlertPanel(TITLE, "It is off.", "OK", NULL, NULL);
}

int main(int argc, char *argv[])
{
    int isOn;

    if (argc == 2 && !strcmp(argv[1], "-serve")) serve();
    NXApp = [Application new];
    [NXApp setMainMenu:[[Menu alloc] initTitle:TITLE]];
    sprintf(folder, "%s/.MacXTClipboard", NXHomeDirectory());
    sprintf(program, "%s/clipboard", folder);
    sprintf(script, "%s/login", folder);
    isOn = !access(program, X_OK);
    [NXApp activateSelf:YES];
    switch (NXRunAlertPanel(TITLE, isOn
            ? "The Mac and NeXTSTEP share what you copy: text, styled text and pictures. Turn that off?"
            : "Share what you copy, text, styled text and pictures, between the Mac and NeXTSTEP? This needs Machine > Network in MacXT.",
        isOn ? "Leave On" : "Turn On", isOn ? "Turn Off" : "Cancel", NULL)) {
    case NX_ALERTDEFAULT:
        if (!isOn) turnOn();
        break;
    case NX_ALERTALTERNATE:
        if (isOn) turnOff();
        break;
    }
    [NXApp free];
    return 0;
}
