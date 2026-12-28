#include "orx.h"

static orxSTATUS orxFASTCALL start(void) {
  return orxObject_CreateFromConfig("Scene") ? orxSTATUS_SUCCESS : orxSTATUS_FAILURE;
}
static orxSTATUS orxFASTCALL tick(void) { return orxSTATUS_SUCCESS; }
static void orxFASTCALL stop(void) {}

int main(int argc, char **argv) {
  orx_Execute(argc, argv, start, tick, stop);
  return 0;
}
