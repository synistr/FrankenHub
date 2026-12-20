#include <assert.h>
#include "../src/Policy.h"

int main(void) {
    for (int local = 0; local <= 1; ++local) {
        for (int other = 0; other <= 1; ++other) {
            for (int mode = FHOff; mode <= FHRemove; ++mode)
                assert(fh_action(mode, false, local, other) == FHSkip);
            assert(fh_action(FHOff, true, local, other) == FHSkip);
            assert(fh_action(99, true, local, other) == FHSkip);
            assert(fh_action(FHRemove, true, local, other) == FHDeleteLocal);
        }
        assert(fh_action(FHEnabled, true, local, true) == FHSkip);
    }
    assert(fh_action(FHEnabled, true, false, false) == FHAdd);
    assert(fh_action(FHEnabled, true, true, false) == FHRefresh);
}
