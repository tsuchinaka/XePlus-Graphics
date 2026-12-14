#ifndef WXEG4_COMPILE_QUEUE_H
#define WXEG4_COMPILE_QUEUE_H
#include <string.h>
/* Apple's sync newLibrary/newPipeline entry points dispatch_sync onto this
   serial queue and wait for MTLCompilerService inside it. Callers that share
   one queue then pile up behind a single compile. */
static inline int wxeg4_on_compiler_connection_queue(const char *label) {
    return label && strcmp(label, "com.apple.MTLCompilerConnectionQueue") == 0;
}
#endif
