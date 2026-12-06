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
#define BENCH_ITERATIONS 1000000UL

/* Fixed work, verified independently of the reported instruction budget. */
static unsigned long cpuWork(void)
{
    volatile unsigned long sum = 0;
    unsigned long i;
    for (i = 0; i < BENCH_ITERATIONS; i++) sum += i;
    return sum;
}
static double guestTime(void)
{
    struct timeval t;
    if (gettimeofday(&t, 0) != 0) return -1;
    return t.tv_sec + t.tv_usec / 1000000.0;
}
static int request(int port, const char *command, char *reply, int capacity)
{
    struct sockaddr_in address;
    struct timeval timeout;
    fd_set ready;
    int fd, count = 0, n, error = 0, length = sizeof error;
    fd = socket(AF_INET, SOCK_STREAM, 0);
    if (fd < 0) return 0;
    fcntl(fd, F_SETFL, FNDELAY);
    bzero((char *)&address, sizeof address);
    address.sin_family = AF_INET;
    address.sin_port = htons(port);
    address.sin_addr.s_addr = inet_addr("10.0.2.2");
    if (connect(fd, (struct sockaddr *)&address, sizeof address) < 0) {
        if (errno != EINPROGRESS) goto failed;
        FD_ZERO(&ready); FD_SET(fd, &ready);
        timeout.tv_sec = 3; timeout.tv_usec = 0;
        if (select(fd + 1, 0, &ready, 0, &timeout) <= 0) goto failed;
        if (getsockopt(fd, SOL_SOCKET, SO_ERROR, (char *)&error, &length) < 0 || error) goto failed;
    }
    if (command && write(fd, command, strlen(command)) != strlen(command)) goto failed;
    while (count < capacity - 1) {
        FD_ZERO(&ready); FD_SET(fd, &ready);
        timeout.tv_sec = 3; timeout.tv_usec = 0;
        if (select(fd + 1, &ready, 0, 0, &timeout) <= 0) goto failed;
        n = read(fd, reply + count, capacity - 1 - count);
        if (n < 0) {
            if (errno == EINTR || errno == EWOULDBLOCK) continue;
            goto failed;
        }
        if (!n) { reply[count] = 0; close(fd); return count > 0; }
        count += n;
    }
failed:
    close(fd); reply[0] = 0; return 0;
}
static double hostTime(void)
{
    char reply[80];
    double time;
    if (!request(3335, "TIME\n", reply, sizeof reply) || sscanf(reply, "TIME %lf", &time) != 1) return -1;
    return time;
}
static double median(double *values)
{
    double a = values[0], b = values[1], c = values[2];
    if (a > b) { double t = a; a = b; b = t; }
    if (b > c) { double t = b; b = c; c = t; }
    return a > b ? a : b;
}
static int matchesSpeed(double baseline, double measured, int speed)
{
    double ratio;
    if (baseline <= 0 || measured <= 0 || (speed != 2 && speed != 4)) return 0;
    ratio = baseline / measured;
    return ratio >= speed * 0.85 && ratio <= speed * 1.15;
}
static void benchmark(char *result)
{
    char snapshot[CAPACITY], path[1024], *home, *line, *end;
    unsigned long key = 2166136261UL, storedKey, check;
    double elapsed[3], hosts[3], start, finish, hs, he, seconds, baseline, oldHost;
    double minimum, maximum;
    int speed = 0, i, fields = 0, version, hostOK = 1;
    FILE *file;
    if (!request(3334, 0, snapshot, sizeof snapshot) || strncmp(snapshot, "MacXT System Info\n", strlen("MacXT System Info\n"))) {
        strcpy(result, "CPU speed not verified: cannot read the running machine. Enable Network and Refresh."); return;
    }
    /* Baselines are specific to CPU, board, RAM, display and workload version. */
    for (line = snapshot; *line; line = end + 1) {
        end = strchr(line, '\n'); if (!end) break;
        if (!strncmp(line, "Super Charger: ", 15)) sscanf(line + 15, "%dx", &speed);
        if (!strncmp(line, "CPU:", 4) || !strncmp(line, "Board:", 6) || !strncmp(line, "RAM:", 4) ||
            !strncmp(line, "Screen (CPU board):", 19) || !strncmp(line, "NeXTdimension screen:", 21)) {
            char *p;
            fields++;
            for (p = line; p < end; p++) key = (key ^ (unsigned char)*p) * 16777619UL;
        }
    }
    home = getenv("HOME");
    if (fields < 4 || (speed != 1 && speed != 2 && speed != 4) || !home || strlen(home) > 900) {
        strcpy(result, "CPU speed not verified: unsupported report or missing home directory."); return;
    }
    sprintf(path, "%s/.MacXT-CPU-Benchmark-v1-%08lx", home, key);
    baseline = oldHost = 0;
    if (speed != 1) {
        file = fopen(path, "r");
        if (file) {
            if (fscanf(file, "%d %lu %lf %lf", &version, &storedKey, &baseline, &oldHost) != 4 || version != 1 || storedKey != key)
                baseline = 0;
            fclose(file);
        }
        if (!(baseline >= 0.1 && baseline < 300)) {
            strcpy(result, "CPU speed not verified: no matching Off baseline.\nStart this same board with Super Charger Off, run this benchmark,\nthen restart at 2x or 4x and run it again. Keep other settings unchanged."); return;
        }
    }
    check = cpuWork(); /* Warm up; 32-bit sum of 0...999999. */
    if (check != 1783293664UL) { strcpy(result, "CPU speed not verified: workload checksum failed."); return; }
    for (i = 0; i < 3; i++) {
        hs = hostTime(); start = guestTime();
        check = cpuWork();
        finish = guestTime(); he = hostTime();
        elapsed[i] = finish - start; hosts[i] = he - hs;
        if (hs < 0 || he <= hs) hostOK = 0;
        if (check != 1783293664UL || start < 0 || elapsed[i] < 0.1 || elapsed[i] >= 300) {
            strcpy(result, "CPU speed not verified: invalid timer interval or workload checksum."); return;
        }
    }
    seconds = median(elapsed);
    minimum = maximum = elapsed[0];
    for (i = 1; i < 3; i++) { if (elapsed[i] < minimum) minimum = elapsed[i]; if (elapsed[i] > maximum) maximum = elapsed[i]; }
    if (maximum - minimum > seconds * 0.10) {
        strcpy(result, "CPU speed not verified: samples varied by more than 10%.\nClose other guest applications and retry; the baseline was not changed."); return;
    }
    if (speed == 1) {
        file = fopen(path, "w");
        if (!file) { strcpy(result, "CPU speed not verified: cannot save the Off baseline."); return; }
        i = fprintf(file, "1 %lu %.9f %.9f\n", key, seconds, hostOK ? median(hosts) : 0);
        if (fclose(file) != 0 || i < 0) { strcpy(result, "CPU speed not verified: baseline write failed."); return; }
        sprintf(result, "Off baseline saved (not yet a speed verification).\nMedian guest time: %.3f seconds; %.0f iterations/guest second.\nRestart this same configuration at 2x or 4x and run again.", seconds, BENCH_ITERATIONS / seconds);
    } else {
        sprintf(result, "%s\nMeasured %.2fx; expected %dx (tolerance +/-15%%).\nMedian guest time: %.3f seconds; Off: %.3f seconds.\n%.0f iterations/guest second; workload checksum passed.",
            matchesSpeed(baseline, seconds, speed) ? "CPU speed verified" : "CPU speed not verified",
            baseline / seconds, speed, seconds, baseline, BENCH_ITERATIONS / seconds);
    }
    if (hostOK) {
        sprintf(result + strlen(result), "\nHost elapsed: %.3f seconds (median, includes timing requests).", median(hosts));
        if (speed != 1 && oldHost > 0) sprintf(result + strlen(result), "\nObserved host-time ratio: %.2fx (not the verification criterion).", oldHost / median(hosts));
    } else strcat(result, "\nHost elapsed unavailable: restart with the updated MacXT.");
    strcat(result, "\nVerifies guest CPU throughput, not physical MHz or all applications.");
}

@interface SystemInfo : Object
{
    id window, fields[ROWS];
    int sock, used, watching, valid;
    char report[CAPACITY], copied[CAPACITY];
}
- refresh:sender;
- copy:sender;
- about:sender;
- runBenchmark:sender;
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
- runBenchmark:sender
{
    char result[2048];
    if (watching) { NXBeep(); return self; }
    [window setTitle:"MacXT System Info - Benchmark running..."];
    [window display];
    benchmark(result);
    [window setTitle:"MacXT System Info"];
    NXRunAlertPanel("CPU Benchmark", "%s", "OK", 0, 0, result);
    return self;
}
- appDidInit:sender
{
    NXRect frame = {{160, 80}, {720, 604}};
    NXRect row = {{16, 569}, {688, 22}};
    NXRect buttonFrame = {{16, 12}, {100, 28}};
    NXRect copyFrame = {{128, 12}, {100, 28}};
    NXRect benchFrame = {{240, 12}, {200, 28}};
    id menu, button;
    int i;

    sock = -1;
    menu = [[Menu alloc] initTitle:"System Info"];
    [[menu addItem:"Info..." action:@selector(about:) keyEquivalent:0] setTarget:self];
    [[menu addItem:"Refresh" action:@selector(refresh:) keyEquivalent:'r'] setTarget:self];
    [[menu addItem:"Copy" action:@selector(copy:) keyEquivalent:'c'] setTarget:self];
    [[menu addItem:"Run CPU Benchmark" action:@selector(runBenchmark:) keyEquivalent:'b'] setTarget:self];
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
    button = [[Button alloc] initFrame:&benchFrame title:"Run CPU Benchmark" tag:0 target:self
                                action:@selector(runBenchmark:) key:0 enabled:YES];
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
    if (argc == 2 && strcmp(argv[1], "--benchmark") == 0) {
        char result[2048];
        benchmark(result); puts(result); return 0;
    }
    if (argc == 2 && strcmp(argv[1], "--benchmark-self-test") == 0) {
        double samples[3] = {3, 1, 2};
        if (cpuWork() != 1783293664UL || median(samples) != 2 ||
            !matchesSpeed(8, 2, 4) || !matchesSpeed(8, 4, 2) ||
            matchesSpeed(8, 8, 4) || matchesSpeed(0, 2, 4) ||
            matchesSpeed(8, 0, 4) || matchesSpeed(8, 2, 1) ||
            matchesSpeed(8, 2.5, 4) || matchesSpeed(8, 1.5, 4)) return 1;
        puts("CPU benchmark self-test passed"); return 0;
    }
    NXApp = [Application new];
    [NXApp setDelegate:[[SystemInfo alloc] init]];
    [NXApp run]; [NXApp free];
    return 0;
}
