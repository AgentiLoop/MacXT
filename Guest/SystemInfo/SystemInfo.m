/* System Info for NeXTSTEP. Build using the command in ReadMe.txt. */
#import <appkit/appkit.h>
#import <sys/types.h>
#import <sys/socket.h>
#import <sys/time.h>
#import <sys/file.h>
#import <netinet/in.h>
#import <libc.h>
#import <errno.h>

#define ROWS 22
#define CAPACITY 4096

@interface SystemInfo : Object
{
    id window, fields[ROWS];
    int sock, used, watching;
    char report[CAPACITY];
}
- refresh:sender;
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
- appDidInit:sender
{
    NXRect frame = {{160, 120}, {720, 560}};
    NXRect row = {{16, 525}, {688, 22}};
    NXRect buttonFrame = {{16, 12}, {100, 28}};
    id menu, button;
    int i;

    sock = -1;
    menu = [[Menu alloc] initTitle:"System Info"];
    [[menu addItem:"Refresh" action:@selector(refresh:) keyEquivalent:'r'] setTarget:self];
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
    [window display]; [window makeKeyAndOrderFront:self];
    return [self refresh:self];
}
- windowWillClose:sender { [self disconnect]; [NXApp terminate:self]; return self; }
@end

int main(int argc, char *argv[])
{
    NXApp = [Application new];
    [NXApp setDelegate:[[SystemInfo alloc] init]];
    [NXApp run]; [NXApp free];
    return 0;
}
