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

#import <sys/stat.h>

/* The disk benchmark file: DISK_BLOCKS blocks of 64 KiB, DISK_MIB MiB. */
#define DISK_BLOCKS 160
#define DISK_MIB 10.0
#define ROWS 28
#define CAPACITY 4096
static char diskRead[160] = "Boot (HOME) read: run Benchmark (cached file I/O).";
static char diskWrite[160] = "Boot (HOME) write: run Benchmark (includes fsync).";
static char ssdRead[160] = "SSD (/pvdata) read: run Benchmark (cached file I/O).";
static char ssdWrite[160] = "SSD (/pvdata) write: run Benchmark (includes fsync).";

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
        timeout.tv_sec = 10; timeout.tv_usec = 0;
        if (select(fd + 1, 0, &ready, 0, &timeout) <= 0) goto failed;
        if (getsockopt(fd, SOL_SOCKET, SO_ERROR, (char *)&error, &length) < 0 || error) goto failed;
    }
    if (command) {
        int sent = 0, total = strlen(command);
        while (sent < total) {
            FD_ZERO(&ready); FD_SET(fd, &ready);
            timeout.tv_sec = 10; timeout.tv_usec = 0;
            if (select(fd + 1, 0, &ready, 0, &timeout) <= 0) goto failed;
            n = write(fd, command + sent, total - sent);
            if (n < 0 && (errno == EINTR || errno == EWOULDBLOCK)) continue;
            if (n <= 0) goto failed;
            sent += n;
        }
    }
    while (count < capacity - 1) {
        FD_ZERO(&ready); FD_SET(fd, &ready);
        timeout.tv_sec = 10; timeout.tv_usec = 0;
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

/* Only a new, private temporary file is written; never a raw disk. */
static void diskBenchmark(const char *home, const char *label, char *diskRead, char *diskWrite)
{
    unsigned char buffer[65536];
    char path[1024], snapshot[CAPACITY], *setting;
    struct stat target, device;
    double start, end, written, readTime;
    int fd = -1, block, i, n, done, speed = 0;
    sprintf(diskRead, "%s read: unavailable (directory missing).", label);
    sprintf(diskWrite, "%s write: unavailable (directory missing).", label);
    if (!strcmp(label, "SSD (/pvdata)")) {
        strcpy(diskRead, "Separate SSD (/pvdata): not mounted.");
        strcpy(diskWrite, "SSD root uses the Boot (HOME) measurements above.");
    }
    if (!home || strlen(home) > 900 || stat(home, &target) != 0) return;
    if (!strcmp(label, "SSD (/pvdata)")) {
        if (stat("/dev/pv0", &device) != 0 || (device.st_mode & S_IFMT) != S_IFBLK || target.st_dev != device.st_rdev) {
            strcpy(diskRead, "SSD (/pvdata) read: unavailable; mount /dev/pv0 first.");
            strcpy(diskWrite, "SSD (/pvdata) write: unavailable; mount /dev/pv0 first.");
            return;
        }
    } else if (stat("/", &device) != 0 || target.st_dev != device.st_dev) {
        strcpy(diskRead, "Boot (HOME) read: unavailable; HOME is not on the boot disk.");
        strcpy(diskWrite, "Boot (HOME) write: unavailable; HOME is not on the boot disk.");
        return;
    }
    sprintf(diskRead, "%s read: measurement failed (I/O, timer or verification).", label);
    sprintf(diskWrite, "%s write: measurement failed (I/O, timer or verification).", label);
    if (request(3334, 0, snapshot, sizeof snapshot) &&
        (setting = strstr(snapshot, "Super Charger: ")) != 0)
        sscanf(setting + 15, "%dx", &speed);
    sprintf(path, "%s/.MacXT-disk-bench-XXXXXX", home);
    fd = mkstemp(path);
    if (fd < 0) return;
    /* Unlink now so an interrupted benchmark cannot leave a file behind. */
    if (unlink(path) != 0) { close(fd); return; }
    for (i = 0; i < sizeof buffer; i++) buffer[i] = (unsigned char)(i * 13 + 5);
    start = hostTime(); if (start < 0) goto failed;
    for (block = 0; block < DISK_BLOCKS; block++) {
        done = 0;
        while (done < sizeof buffer) {
            n = write(fd, buffer + done, sizeof buffer - done);
            if (n < 0 && errno == EINTR) continue;
            if (n <= 0) goto failed;
            done += n;
        }
    }
    if (fsync(fd) != 0) goto failed;
    end = hostTime(); if (end <= start) goto failed;
    written = end - start;
    if (lseek(fd, 0, L_SET) < 0) goto failed;
    start = hostTime(); if (start < 0) goto failed;
    for (block = 0; block < DISK_BLOCKS; block++) {
        done = 0;
        while (done < sizeof buffer) {
            n = read(fd, buffer + done, sizeof buffer - done);
            if (n < 0 && errno == EINTR) continue;
            if (n <= 0) goto failed;
            done += n;
        }
    }
    end = hostTime(); if (end <= start) goto failed;
    readTime = end - start;
    /* Verified in a second, untimed pass: a byte loop in the guest is slower than the read. */
    if (lseek(fd, 0, L_SET) < 0) goto failed;
    for (block = 0; block < DISK_BLOCKS; block++) {
        done = 0;
        while (done < sizeof buffer) {
            n = read(fd, buffer + done, sizeof buffer - done);
            if (n < 0 && errno == EINTR) continue;
            if (n <= 0) goto failed;
            done += n;
        }
        for (i = 0; i < sizeof buffer; i++)
            if (buffer[i] != (unsigned char)(i * 13 + 5)) goto failed;
    }
    close(fd);
    sprintf(diskRead, "%s read: %.2f MiB/s (%dx, cached + verified, host time)", label, DISK_MIB / readTime, speed);
    sprintf(diskWrite, "%s write: %.2f MiB/s (%dx, fsync, host time)", label, DISK_MIB / written, speed);
    return;
failed:
    close(fd);
}
#define BENCH_ITERATIONS 1000000UL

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
static void cpuBenchmark(char *result)
{
    char snapshot[CAPACITY], path[1024], *home, *line, *end;
    unsigned long key = 2166136261UL, storedKey, check;
    double elapsed[3], hosts[3], start, finish, hs, he, seconds, baseline = 0, oldHost = 0;
    double minimum, maximum;
    int speed = 0, i, fields = 0, version, hostOK = 1;
    FILE *file;
    if (!request(3334, 0, snapshot, sizeof snapshot) ||
        strncmp(snapshot, "MacXT System Info\n", strlen("MacXT System Info\n"))) {
        strcpy(result, "CPU setting unavailable: enable Network and Refresh."); return;
    }
    /* Keep compatibility with the original configuration-specific baseline. */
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
    if (speed != 1 && speed != 2 && speed != 4) {
        strcpy(result, "CPU setting unavailable: unsupported running-machine report."); return;
    }
    sprintf(result, "Running CPU: %dx%s\n", speed, speed == 1 ? " (Super Charger Off)" : " Super Charger");
    result += strlen(result);
    home = getenv("HOME");
    if (fields < 4 || !home || strlen(home) > 900) {
        strcpy(result, "CPU measurement unavailable: unsupported report or missing home directory."); return;
    }
    sprintf(path, "%s/.MacXT-CPU-Benchmark-v1-%08lx", home, key);
    if (speed != 1) {
        file = fopen(path, "r");
        if (file) {
            if (fscanf(file, "%d %lu %lf %lf", &version, &storedKey, &baseline, &oldHost) != 4 ||
                version != 1 || storedKey != key) baseline = 0;
            fclose(file);
        }
        if (!(baseline >= 0.1 && baseline < 300)) baseline = 0;
    }
    check = cpuWork();
    if (check != 1783293664UL) { strcpy(result, "CPU measurement failed: workload checksum."); return; }
    for (i = 0; i < 3; i++) {
        hs = hostTime(); start = guestTime();
        check = cpuWork();
        finish = guestTime(); he = hostTime();
        elapsed[i] = finish - start; hosts[i] = he - hs;
        if (hs < 0 || he <= hs) hostOK = 0;
        if (check != 1783293664UL || start < 0 || elapsed[i] < 0.1 || elapsed[i] >= 300) {
            strcpy(result, "CPU measurement failed: timer or workload checksum."); return;
        }
    }
    seconds = median(elapsed);
    minimum = maximum = elapsed[0];
    for (i = 1; i < 3; i++) { if (elapsed[i] < minimum) minimum = elapsed[i]; if (elapsed[i] > maximum) maximum = elapsed[i]; }
    if (maximum - minimum > seconds * 0.10) {
        strcpy(result, "CPU samples varied by more than 10%; retry with other guest apps closed.\nBaseline unchanged."); return;
    }
    if (speed == 1) {
        file = fopen(path, "w");
        if (!file) { strcpy(result, "Cannot save the 1x baseline."); return; }
        i = fprintf(file, "1 %lu %.9f %.9f\n", key, seconds, hostOK ? median(hosts) : 0);
        if (fclose(file) != 0 || i < 0) { strcpy(result, "1x baseline write failed."); return; }
        strcpy(result, "1x baseline saved. Run at 2x or 4x to compare.");
    } else if (baseline > 0) {
        sprintf(result, "Measured CPU: %.2fx versus 1x; expected %dx.\n%s (tolerance +/-15%%).",
            baseline / seconds, speed,
            matchesSpeed(baseline, seconds, speed) ? "Matches the running setting" : "Does not match the running setting");
    } else {
        strcpy(result, "Measured CPU ratio: unavailable (no matching 1x baseline).\nRun once with Super Charger Off, then rerun at this setting.");
    }
    sprintf(result + strlen(result), "\nIn-guest workload: %.3f guest seconds (median of 3).", seconds);
    if (hostOK) {
        sprintf(result + strlen(result), "\nHost elapsed: %.3f seconds (includes timing requests).", median(hosts));
        if (speed != 1 && baseline > 0 && oldHost > 0)
            sprintf(result + strlen(result), " Host ratio: %.2fx.", oldHost / median(hosts));
    }
    strcat(result, "\nCPU ratio uses guest time, not host acceleration.");
}
static void benchmark(char *result)
{
    cpuBenchmark(result);
    diskBenchmark(getenv("HOME"), "Boot (HOME)", diskRead, diskWrite);
    diskBenchmark("/pvdata", "SSD (/pvdata)", ssdRead, ssdWrite);
    sprintf(result + strlen(result), "\n\n%s\n%s\n%s\n%s\n10 MiB per disk; includes timing requests and cache; read verified untimed.", diskRead, diskWrite, ssdRead, ssdWrite);
}

@interface SystemInfo : Object
{
    id window, fields[ROWS];
    int sock, used, watching, valid;
    char report[CAPACITY], copied[CAPACITY], benchmarkResult[2048];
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
    for (row = 0; row < ROWS - 4; row++) {
        end = strchr(line, '\n');
        if (end) *end = 0;
        [fields[row] setStringValue:line];
        line = end ? end + 1 : line + strlen(line);
    }
    [fields[ROWS - 4] setStringValue:diskRead];
    [fields[ROWS - 3] setStringValue:diskWrite];
    [fields[ROWS - 2] setStringValue:ssdRead];
    [fields[ROWS - 1] setStringValue:ssdWrite];
    [window display];
    return self;
}
- copy:sender
{
    char answer[16], complete[8192], command[8224];
    id pasteboard;

    if (!valid) { NXBeep(); return self; }
    if (benchmarkResult[0])
        sprintf(complete, "%s\nLatest CPU and Disk Benchmark:\n%s\n", copied, benchmarkResult);
    else
        sprintf(complete, "%s\n%s\n%s\n%s\n%s\nCPU benchmark: not run.\n", copied, diskRead, diskWrite, ssdRead, ssdWrite);
    pasteboard = [Pasteboard new];
    [pasteboard declareTypes:&NXAsciiPboardType num:1 owner:nil];
    [pasteboard writeType:NXAsciiPboardType data:complete length:strlen(complete)];
    sprintf(command, "COPY %d\n%s", (int)strlen(complete), complete);
    if (request(3335, command, answer, sizeof answer) && !strcmp(answer, "OK\n")) return self;
    NXRunAlertPanel("System Info", "Copied in NeXTSTEP, but the Mac clipboard was not updated.", "OK", 0, 0);
    return self;
}
- runBenchmark:sender
{
    if (watching) { NXBeep(); return self; }
    [window setTitle:"MacXT System Info - Benchmark running..."];
    [window display];
    benchmark(benchmarkResult);
    [window setTitle:"MacXT System Info"];
    [fields[ROWS - 4] setStringValue:diskRead];
    [fields[ROWS - 3] setStringValue:diskWrite];
    [fields[ROWS - 2] setStringValue:ssdRead];
    [fields[ROWS - 1] setStringValue:ssdWrite];
    [window display];
    return self;
}
- appDidInit:sender
{
    NXRect frame = {{120, 40}, {640, 692}};
    NXRect row = {{16, 657}, {608, 22}};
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
    [[menu addItem:"Run Benchmark" action:@selector(runBenchmark:) keyEquivalent:'b'] setTarget:self];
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
    button = [[Button alloc] initFrame:&benchFrame title:"Run Benchmark" tag:0 target:self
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
    NXApp = [Application new];
    [NXApp setDelegate:[[SystemInfo alloc] init]];
    [NXApp run]; [NXApp free];
    return 0;
}
