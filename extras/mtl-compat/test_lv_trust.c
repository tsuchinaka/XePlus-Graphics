#include <stdio.h>
#include <dlfcn.h>
int main(int argc, char **argv) {
    void *h = dlopen(argv[1], RTLD_NOW);
    printf("dlopen(%s) -> %p err=%s\n", argv[1], h, h ? "OK" : dlerror());
    return h ? 0 : 1;
}
