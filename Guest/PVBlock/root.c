/* MacXT PV root strategy; MIT, see ../../LICENSE.
 * Compiled with the native NeXTSTEP 3.3 Developer compiler:
 * cc -DKERNEL -DMACH_USER_API -DMACH -O -c root.c -o root.o
 * SSDConverter.swift embeds only this object's __text, with relocations.
 * Supported kernel hashes and partition layout are checked by the converter.
 * This redirects the sd block strategy; do not attach extra SCSI hard disks.
 */
#import <sys/types.h>
#import <sys/buf.h>
#import <sys/errno.h>
extern void *map_addr(void *, int);
extern unsigned int pmap_extract(void *, unsigned int);
extern void *kernel_pmap;
extern void biodone(struct buf *);
static volatile unsigned int *pv;
void pv_root_strategy(struct buf *bp)
{
    unsigned int left = bp->b_bcount, address = (unsigned int)bp->b_un.b_addr;
    unsigned int block = bp->b_blkno * 2 + 320, physical, n;
    bp->b_resid = left;
    if (!pv) pv = map_addr((void *)0x40000000, 64);
    if (!pv || pv[0] != 0x4d584244 || bp->b_blkno < 0 || (left & 511) ||
        ((bp->b_flags & B_PHYS) && !(bp->b_flags & B_KERNSPACE))) goto failed;
    while (left) {
        physical = pmap_extract(kernel_pmap, address);
        if (!physical || (physical & 511)) goto failed;
        n = 8192 - (physical & 8191);
        if (n > left) n = left;
        pv[6] = block; pv[7] = physical; pv[8] = n;
        pv[9] = (bp->b_flags & B_READ) ? 1 : 2;
        if (pv[10] || pv[11] != n) goto failed;
        left -= n; address += n; block += n / 512;
        bp->b_resid = left;
    }
    if (!(bp->b_flags & (B_READ | B_ASYNC))) {
        pv[9] = 3;
        if (pv[10]) goto failed;
    }
    biodone(bp);
    return;
failed:
    bp->b_error = EIO; bp->b_flags |= B_ERROR;
    biodone(bp);
}
