/* A large-address-aware 32-bit program must not get one 2 GB block, as on
 * Windows: FreeArc's unarc.dll (FitGirl and other repack installers) searches
 * the largest block with 32-bit (a+b)/2 and spins forever once 2 GB succeeds.
 * Built with --large-address-aware by scripts/smoke-test.sh; exits 42 when the
 * reservation is refused.
 */
#include <windows.h>
#include <stdio.h>

int main(void)
{
    void *block = VirtualAlloc(NULL, 0x7fffffff, MEM_RESERVE, PAGE_READWRITE);

    if (block)
    {
        printf("gbe: 2gb-block reserved at %p\n", block);
        VirtualFree(block, 0, MEM_RELEASE);
        return 1;
    }
    printf("gbe: 2gb-block refused\n");
    return 42;
}
