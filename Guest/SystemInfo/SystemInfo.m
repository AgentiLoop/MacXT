/* System Info for NeXTSTEP 3.3 and OPENSTEP 4.2 (68k) under MacXT.
 * Copyright (c) 2026 Todd Bruss, AgentiLoop.ai. MIT License; see LICENSE.txt.
 * Written from scratch on macOS; designed to work with the MacXT emulator only.
 * Build using the command in ReadMe.txt. */
#import <appkit/appkit.h>
#import <sys/types.h>
#import <sys/socket.h>
#import <sys/time.h>
#import <sys/file.h>
#import <netinet/in.h>
#import <libc.h>
#import <errno.h>

#define ROWS 24
#define CAPACITY 4096

@interface SystemInfo : Object
{
    id window, fields[ROWS];
    int sock, used, watching, valid;
    char report[CAPACITY], copied[CAPACITY];
}
- refresh:sender;
- copy:sender;
- about:sender;
- readSocket;
@end

static void ready(int fd, void *context) { [(id)context readSocket]; }

@implementation SystemInfo
- disconnect
{
    if (watching) { DPSRemoveFD(sock); watching = 0; }
    if (sock >= 0) { close(sock); sock = -1; }
    return self;
}
- message:(const char *)message
{
    int i;
    for (i = 0; i < ROWS; i++) [fields[i] setStringValue:i == 0 ? message : ""];
    [window display];
    return self;
}
- refresh:sender
{
    struct sockaddr_in address;
    struct timeval timeout;
    fd_set writes;
    int error = 0, length = sizeof error;

    [self disconnect];
    used = 0;
    valid = 0;
    [self message:"Connecting to MacXT..."];
    sock = socket(AF_INET, SOCK_STREAM, 0);
    if (sock < 0) goto failed;
    fcntl(sock, F_SETFL, FNDELAY);
    bzero((char *)&address, sizeof address);
    address.sin_family = AF_INET;
    address.sin_port = htons(3334);
    address.sin_addr.s_addr = inet_addr("10.0.2.2");
    if (connect(sock, (struct sockaddr *)&address, sizeof address) < 0) {
        if (errno != EINPROGRESS) goto failed;
        FD_ZERO(&writes); FD_SET(sock, &writes);
        timeout.tv_sec = 2; timeout.tv_usec = 0;
        if (select(sock + 1, 0, &writes, 0, &timeout) <= 0) goto failed;
        if (getsockopt(sock, SOL_SOCKET, SO_ERROR, (char *)&error, &length) < 0 || error) goto failed;
    }
    DPSAddFD(sock, ready, (void *)self, NX_MODALRESPTHRESHOLD);
    watching = 1;
    return self;
failed:
    [self disconnect];
    [self message:"Cannot reach System Info. Enable Machine > Network in the updated MacXT."];
    return self;
}
- readSocket
{
    int count, row;
    char *line, *end;

    count = read(sock, report + used, CAPACITY - 1 - used);
    if (count < 0) {
        if (errno == EINTR || errno == EWOULDBLOCK) return self;
        [self disconnect];
        return [self message:"Connection failed. Choose Refresh to try again."];
    }
    used += count;
    if (used == CAPACITY - 1) {
        [self disconnect];
        return [self message:"Invalid report: too large."];
    }
    if (count != 0) return self;
    [self disconnect];
    report[used] = 0;
    if (used < strlen("MacXT System Info\n") || strncmp(report, "MacXT System Info\n", strlen("MacXT System Info\n")) != 0)
        return [self message:"No valid report. Run the updated MacXT and choose Refresh."];
    strcpy(copied, report);
    valid = 1;
    line = report;
    for (row = 0; row < ROWS; row++) {
        end = strchr(line, '\n');
        if (end) *end = 0;
        [fields[row] setStringValue:line];
        line = end ? end + 1 : line + strlen(line);
    }
    [window display];
    return self;
}
- copy:sender
{
    struct sockaddr_in address;
    char answer[16];
    int host, count = 0, got;
    id pasteboard;

    if (!valid) { NXBeep(); return self; }
    pasteboard = [Pasteboard new];
    [pasteboard declareTypes:&NXAsciiPboardType num:1 owner:nil];
    [pasteboard writeType:NXAsciiPboardType data:copied length:strlen(copied)];
    /* The Mac copies its own report; the guest sends only this fixed command. */
    host = socket(AF_INET, SOCK_STREAM, 0);
    if (host < 0) goto failed;
    bzero((char *)&address, sizeof address);
    address.sin_family = AF_INET;
    address.sin_port = htons(3335);
    address.sin_addr.s_addr = inet_addr("10.0.2.2");
    if (connect(host, (struct sockaddr *)&address, sizeof address) < 0) goto closing;
    if (write(host, "COPY\n", 5) != 5) goto closing;
    while (count < sizeof answer - 1 && (got = read(host, answer + count, sizeof answer - 1 - count)) > 0) count += got;
    answer[count] = 0;
    close(host);
    if (strcmp(answer, "OK\n") == 0) return self;
    goto failed;
closing:
    close(host);
failed:
    NXRunAlertPanel("System Info", "Copied in NeXTSTEP, but the Mac clipboard was not updated.", "OK", 0, 0);
    return self;
}
- appDidInit:sender
{
    NXRect frame = {{160, 80}, {720, 604}};
    NXRect row = {{16, 569}, {688, 22}};
    NXRect buttonFrame = {{16, 12}, {100, 28}};
    NXRect copyFrame = {{128, 12}, {100, 28}};
    id menu, button;
    int i;

    sock = -1;
    menu = [[Menu alloc] initTitle:"System Info"];
    [[menu addItem:"Info..." action:@selector(about:) keyEquivalent:0] setTarget:self];
    [[menu addItem:"Refresh" action:@selector(refresh:) keyEquivalent:'r'] setTarget:self];
    [[menu addItem:"Copy" action:@selector(copy:) keyEquivalent:'c'] setTarget:self];
    [[menu addItem:"Hide" action:@selector(hide:) keyEquivalent:'h'] setTarget:NXApp];
    [[menu addItem:"Quit" action:@selector(terminate:) keyEquivalent:'q'] setTarget:NXApp];
    [menu sizeToFit]; [NXApp setMainMenu:menu];
    window = [[Window alloc] initContent:&frame style:NX_TITLEDSTYLE backing:NX_BUFFERED
                              buttonMask:NX_CLOSEBUTTONMASK | NX_MINIATURIZEBUTTONMASK defer:NO];
    [window setTitle:"MacXT System Info"];
    [window setDelegate:self];
    for (i = 0; i < ROWS; i++) {
        fields[i] = [[TextField alloc] initFrame:&row];
        [fields[i] setEditable:NO];
        [fields[i] setSelectable:YES];
        [fields[i] setBezeled:NO];
        [fields[i] setBackgroundGray:NX_LTGRAY];
        [[window contentView] addSubview:fields[i]];
        row.origin.y -= 22;
    }
    button = [[Button alloc] initFrame:&buttonFrame title:"Refresh" tag:0 target:self
                                action:@selector(refresh:) key:0 enabled:YES];
    [[window contentView] addSubview:button];
    button = [[Button alloc] initFrame:&copyFrame title:"Copy" tag:0 target:self
                                action:@selector(copy:) key:0 enabled:YES];
    [[window contentView] addSubview:button];
    [window display]; [window makeKeyAndOrderFront:self];
    return [self refresh:self];
}
- windowWillClose:sender { [self disconnect]; [NXApp terminate:self]; return self; }
- about:sender
{
    NXRunAlertPanel("About System Info",
        "System Info by Todd Bruss. Copyright (c) 2026 AgentiLoop.ai. MIT License. "
        "Written from scratch on macOS for NeXTSTEP 3.3 and OPENSTEP 4.2 (68k), for the MacXT emulator only.",
        "OK", 0, 0);
    return self;
}
@end

int main(int argc, char *argv[])
{
    NXApp = [Application new];
    [NXApp setDelegate:[[SystemInfo alloc] init]];
    [NXApp run]; [NXApp free];
    return 0;
}
