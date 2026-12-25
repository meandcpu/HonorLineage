# Safety Guard & Guest Lock/UDFPS Patchers

This directory contains:

1. **15 pure-stdlib Python Host-protection guard scripts** (`guest_app_id_offset.py`, `guest_no_*`, `guest_own_*`, `guest_pdb_*`, `guest_power_guards.py`).
2. **3 Guest lock & Honor 400 optical UDFPS patchers + Java helpers:**
   - `guest_local_lock.py` + `OneOSGuestLock.java`
   - `honor_guest_fp.py` + `HonorGuestFp.java`
   - `guest_fp_own_cleanup.py`

> **Build-time rule:** `OneOSGuestLock.java` and `HonorGuestFp.java` must stay single top-level classes (no inner classes or lambdas). `patcher/build_overlays.py` compiles them automatically into `work/compiled_smali/` (`1 class, 1 smali`, fail-closed).

See [docs/SAFETY_GUARDS.md](../../docs/SAFETY_GUARDS.md) for full details.
