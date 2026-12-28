//
//  Use this file to import your target's public headers that you would like to expose to Swift.
//

#include "MachOUtils.h"
#include "iconPoc.h"

#include <stdint.h>
char *signos_personal_run(const char *request, int32_t (*prompt)(void));
void signos_personal_free(char *reply);
