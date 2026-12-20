#pragma once
#include <stdbool.h>

// Off and cleanup are intentionally different. An unreadable preference file
// must never be treated as permission to edit a home.
typedef enum { FHOff, FHEnabled, FHRemove } FHMode;
typedef enum { FHSkip, FHAdd, FHRefresh, FHDeleteLocal } FHAction;

static inline FHAction fh_action(FHMode mode, bool owner, bool hasLocal, bool hasOther) {
    if (!owner) return FHSkip;
    if (mode == FHRemove) return FHDeleteLocal;
    if (mode != FHEnabled || hasOther) return FHSkip;
    return hasLocal ? FHRefresh : FHAdd;
}
