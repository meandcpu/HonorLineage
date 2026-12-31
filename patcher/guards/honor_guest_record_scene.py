#!/usr/bin/env python3
"""Wire HonorGuestRecordScene into services.jar RecordingActivityMonitor.

Replicates MagicOS HnRecordingActivityMonitor's AudioSystem.setParameters("RECORD_SCENE=<scene>")
dispatch so libhonorprocessing_9.0.so leaves scene="off" (GAIN/IMEDIA bypass) and enables IMEDIA
AGC/DRC/beamforming for active recording apps.

Fail-closed and idempotent:
  1. Copies HonorGuestRecordScene.smali beside RecordingActivityMonitor.smali.
  2. In RecordingActivityMonitor.<init>(Context): calls HonorGuestRecordScene.seedDefault()V
     before return-void so HonorProcessing pre-warms in scene="default" after boot.
  3. In RecordingActivityMonitor.onRecordingConfigurationChanged(...): bumps .locals 0 -> .locals 1
     (verifying locals + 13 <= 16) and dispatches onRecordingEvent(mPackMan, p1, p3, p5, p7)
     before register shuffling.

Usage: honor_guest_record_scene.py <smali_root> [compiled_HonorGuestRecordScene.smali]
Prints the smali_* directories it changed, one per line.
"""
import os
import re
import shutil
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
HELPER = "Lcom/android/server/audio/HonorGuestRecordScene;"
RAM_REL = os.path.join("com", "android", "server", "audio", "RecordingActivityMonitor.smali")

CTOR_SIG = ".method public constructor <init>(Landroid/content/Context;)V"
ON_REC_SIG = (
    ".method public onRecordingConfigurationChanged("
    "IIIIIIZ[I[Landroid/media/audiofx/AudioEffect$Descriptor;"
    "[Landroid/media/audiofx/AudioEffect$Descriptor;ILjava/lang/String;)V"
)


def find_unique_file(root, rel):
    hits = []
    for entry in sorted(os.listdir(root)):
        if not entry.startswith("smali"):
            continue
        cand = os.path.join(root, entry, rel)
        if os.path.isfile(cand):
            hits.append((entry, cand))
    if len(hits) != 1:
        raise RuntimeError(f"Expected exactly 1 {rel} under {root}, found {len(hits)}: {hits}")
    return hits[0]


def patch_ctor(txt):
    start = txt.find(CTOR_SIG)
    if start == -1:
        raise RuntimeError(f"Missing {CTOR_SIG}")
    end = txt.find(".end method", start)
    if end == -1:
        raise RuntimeError("Unterminated <init> method")
    body = txt[start:end]
    if f"{HELPER}->seedDefault()V" in body:
        return txt, False
    ret_hits = list(re.finditer(r"^\s*return-void\s*$", body, re.M))
    if len(ret_hits) != 1:
        raise RuntimeError(f"Expected 1 return-void in <init>, found {len(ret_hits)}")
    pos = start + ret_hits[0].start()
    ins = (
        "    # honorlineage: pre-warm HonorProcessing RECORD_SCENE=default\n"
        f"    invoke-static {{}}, {HELPER}->seedDefault()V\n\n"
    )
    return txt[:pos] + ins + txt[pos:], True


def patch_on_recording_changed(txt):
    start = txt.find(ON_REC_SIG)
    if start == -1:
        raise RuntimeError(f"Missing {ON_REC_SIG}")
    end = txt.find(".end method", start)
    if end == -1:
        raise RuntimeError("Unterminated onRecordingConfigurationChanged method")
    body = txt[start:end]
    if f"{HELPER}->onRecordingEvent(" in body:
        return txt, False
    m_loc = re.search(r"^(\s*\.locals\s+(\d+))\s*$", body, re.M)
    if not m_loc:
        raise RuntimeError("Missing .locals directive in onRecordingConfigurationChanged")
    n_locals = int(m_loc.group(2))
    new_locals = max(n_locals, 1)
    if new_locals + 13 > 16:
        raise RuntimeError(
            f"Cannot safely add local v0 in onRecordingConfigurationChanged: locals={n_locals}"
        )
    ins = (
        f"    .locals {new_locals}\n\n"
        "    # honorlineage: set HonorProcessing RECORD_SCENE for active recording app\n"
        "    iget-object v0, p0, Lcom/android/server/audio/RecordingActivityMonitor;->mPackMan:"
        "Landroid/content/pm/PackageManager;\n\n"
        "    invoke-static {v0, p1, p3, p5, p7}, "
        f"{HELPER}->onRecordingEvent(Landroid/content/pm/PackageManager;IIIZ)V"
    )
    new_body = body[:m_loc.start()] + ins + body[m_loc.end():]
    return txt[:start] + new_body + txt[end:], True


def main():
    if len(sys.argv) < 2 or len(sys.argv) > 3:
        print(f"Usage: {sys.argv[0]} <smali_root> [HonorGuestRecordScene.smali]", file=sys.stderr)
        sys.exit(2)

    smali_root = sys.argv[1]
    if not os.path.isdir(smali_root):
        raise RuntimeError(f"Not a directory: {smali_root}")

    if len(sys.argv) == 3:
        helper_src = sys.argv[2]
    else:
        helper_src = os.path.join(HERE, "HonorGuestRecordScene.smali")
    if not os.path.isfile(helper_src):
        raise RuntimeError(f"Missing helper smali: {helper_src}")

    smali_dir, ram_path = find_unique_file(smali_root, RAM_REL)
    helper_dst = os.path.join(os.path.dirname(ram_path), "HonorGuestRecordScene.smali")

    txt = open(ram_path, "r", encoding="utf-8").read()
    txt, c1 = patch_ctor(txt)
    txt, c2 = patch_on_recording_changed(txt)

    if c1 or c2:
        open(ram_path, "w", encoding="utf-8").write(txt)
    if (not os.path.isfile(helper_dst)) or open(helper_dst, "rb").read() != open(helper_src, "rb").read():
        shutil.copy2(helper_src, helper_dst)

    print(smali_dir)


if __name__ == "__main__":
    main()
