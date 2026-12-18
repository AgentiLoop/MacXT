/* MacXT PV block driver for NeXTSTEP 3.3/m68k. MIT; see ../../LICENSE.
 * Secondary whole-image device only: no partitions, boot, swap or unload.
 * Build with the native 3.3 Developer tools. The ABI is defined in
 * Packages/MacXTPlus/PVBlock/CLEANROOM_SPEC.md (Part 3).
 */
#import <kernserv/kern_server_types.h>
#import <kernserv/prototypes.h>
/* The 3.3 SDK's spl.h includes an unpublished mach/features.h. */
static __inline__ unsigned short pv_splhigh(void)
{
    unsigned short prior;
    __asm__ volatile ("movw sr,%0; movw #0x2700,sr" : "=d" (prior) : : "memory");
    return prior;
}
static __inline__ void pv_splx(unsigned short prior)
{
    __asm__ volatile ("movw %0,sr" : : "d" (prior) : "memory");
}
#define splhigh() pv_splhigh()
#define splx(value) pv_splx(value)
#import <sys/conf.h>
#import <sys/errno.h>
#import <sys/file.h>
#import <sys/ioctl.h>
#import <sys/uio.h>

kern_server_t instance;
struct pmap;
extern struct pmap *kernel_pmap;
extern unsigned int pmap_extract(struct pmap *, unsigned int);
extern int seltrue(void);

#define PV_BASE 0x40000000
#define PV_MAGIC 0x4d584244
#define PV_FLUSH _IO('X', 1)
#define PV_SIZE _IOR('X', 2, unsigned int)
#define PAGE 8192
static volatile unsigned int *regs;
static unsigned int sectors;
static int block_major = -1, raw_major = -1;

static int pv_flush(void)
{
    int s = splhigh(), error;
    regs[9] = 3;
    error = regs[10] ? EIO : 0;
    splx(s);
    return error;
}

/* Kernel buffers need not be physically contiguous. Submit one page at a time. */
static int pv_transfer(char *buffer, unsigned int block, int count, int reading, int *done)
{
    unsigned int physical, n;
    int s, error;
    *done = 0;
    if (count < 0 || (count & 511) || block > sectors ||
        (unsigned int)count / 512 > sectors - block) return EINVAL;
    while (*done < count) {
        physical = pmap_extract(kernel_pmap, (unsigned int)(buffer + *done));
        if (!physical || (physical & 511)) return EFAULT;
        n = PAGE - (physical & (PAGE - 1));
        if (n > count - *done) n = count - *done;
        s = splhigh();
        regs[6] = block + *done / 512;
        regs[7] = physical;
        regs[8] = n;
        regs[9] = reading ? 1 : 2;
        error = regs[10] || regs[11] != n;
        splx(s);
        if (error) return EIO;
        *done += n;
    }
    return 0;
}

static int pv_open(int dev, int flags)
{
    if (!regs || minor(dev) != 0) return ENXIO;
    if ((flags & FWRITE) && !(regs[5] & 1)) return EROFS;
    return 0;
}

static int pv_close(int dev, int flags)
{
    return pv_flush();
}

static int pv_strategy(struct buf *bp)
{
    int error, done = 0;
    bp->b_resid = bp->b_bcount;
    if (minor(bp->b_dev) != 0 || bp->b_blkno < 0) error = ENXIO;
    else if ((bp->b_flags & B_PHYS) && !(bp->b_flags & B_KERNSPACE)) error = EINVAL;
    else if ((unsigned int)bp->b_blkno > sectors / 2) error = EINVAL;
    else error = pv_transfer(bp->b_un.b_addr, (unsigned int)bp->b_blkno * 2, bp->b_bcount,
                             bp->b_flags & B_READ, &done);
    bp->b_resid -= done;
    if (!error && !(bp->b_flags & (B_READ | B_ASYNC))) error = pv_flush();
    if (error) { bp->b_error = error; bp->b_flags |= B_ERROR; }
    biodone(bp);
    return 0;
}

/* Raw I/O uses a private wired bounce buffer, never a user virtual address as DMA. */
static int pv_raw(int dev, struct uio *uio, int reading)
{
    char *allocation, *buffer;
    struct iovec *iov;
    unsigned int block;
    int error = 0, n, done;
    if (minor(dev) != 0) return ENXIO;
    if ((uio->uio_offset & 511) || uio->uio_resid < 0 ||
        (uio->uio_resid & 511)) return EINVAL;
    if (uio->uio_segflg != UIO_SYSSPACE && uio->uio_segflg != UIO_USERSPACE) return EINVAL;
    block = (unsigned int)uio->uio_offset / 512;
    if (block > sectors || (unsigned int)uio->uio_resid / 512 > sectors - block) return EINVAL;
    allocation = (char *)kalloc(PAGE * 2);
    if (!allocation) return ENOMEM;
    buffer = (char *)(((unsigned int)allocation + PAGE - 1) & ~(PAGE - 1));
    while (uio->uio_resid > 0) {
        if (uio->uio_iovcnt <= 0) { error = EINVAL; break; }
        iov = uio->uio_iov;
        if (!iov->iov_len) { uio->uio_iov++; uio->uio_iovcnt--; continue; }
        if (iov->iov_len < 0 || (iov->iov_len & 511)) { error = EINVAL; break; }
        n = iov->iov_len < PAGE ? iov->iov_len : PAGE;
        if (n > uio->uio_resid) n = uio->uio_resid;
        if (!reading) {
            if (uio->uio_segflg == UIO_SYSSPACE) bcopy(iov->iov_base, buffer, n);
            else if (copyin(iov->iov_base, buffer, n)) { error = EFAULT; break; }
        }
        error = pv_transfer(buffer, (unsigned int)uio->uio_offset / 512, n, reading, &done);
        if (error) break;
        if (reading) {
            if (uio->uio_segflg == UIO_SYSSPACE) bcopy(buffer, iov->iov_base, n);
            else if (copyout(buffer, iov->iov_base, n)) { error = EFAULT; break; }
        }
        iov->iov_base += n; iov->iov_len -= n;
        uio->uio_offset += n; uio->uio_resid -= n;
    }
    kfree(allocation, PAGE * 2);
    return error;
}

static int pv_read(int dev, struct uio *uio) { return pv_raw(dev, uio, 1); }
static int pv_write(int dev, struct uio *uio) { return pv_raw(dev, uio, 0); }
static int pv_ioctl(int dev, int command, caddr_t data, int flags)
{
    if (minor(dev) != 0) return ENXIO;
    if (command == PV_FLUSH) return pv_flush();
    if (command == PV_SIZE) { *(unsigned int *)data = sectors; return 0; }
    return ENOTTY;
}

/* NeXT calls d_psize for the device block size; strategy block numbers use this unit. */
static int pv_blocksize(int dev) { return 1024; }

static struct bdevsw block_switch = {
    pv_open, pv_close, pv_strategy, nodev, pv_blocksize, 0
};
static struct cdevsw raw_switch = {
    pv_open, pv_close, pv_read, pv_write, pv_ioctl,
    nodev, nulldev, seltrue, nodev, nodev, nodev
};

/* Device-switch entries remain live until reboot; never release this module. */
int pv_shutdown(int argument)
{
    return EBUSY;
}

void pv_init(void)
{
    int i, s;
    regs = (volatile unsigned int *)map_addr((caddr_t)PV_BASE, 64);
    if (!regs || !probe_rb((void *)regs) || regs[0] != PV_MAGIC ||
        regs[1] != 1 || regs[3] != 512 || regs[4] < PAGE ||
        !regs[2] || regs[2] > 0x3fffff) {
        printf("MacXT PV: missing/incompatible device (maximum image <2 GiB)\n");
        regs = 0; return;
    }
    sectors = regs[2];
    s = splhigh();
    for (i = 1; i < nblkdev; i++)
        if (bdevsw[i].d_open == nodev && bdevsw[i].d_strategy == nodev) { block_major = i; break; }
    for (i = 1; i < nchrdev; i++)
        if (cdevsw[i].d_open == nodev && cdevsw[i].d_read == nodev &&
            cdevsw[i].d_write == nodev) { raw_major = i; break; }
    if (block_major >= 0 && raw_major >= 0) {
        bdevsw[block_major] = block_switch;
        cdevsw[raw_major] = raw_switch;
    } else { block_major = raw_major = -1; }
    splx(s);
    printf("MacXT PV: block major %d raw major %d sectors %u; resident until reboot\n",
           block_major, raw_major, sectors);
}
