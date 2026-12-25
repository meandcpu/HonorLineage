#!/usr/bin/env python3
"""Wire HonorGuestFp (throwaway UID 90 Gatekeeper + Honor HIDL 2.1 gid=90 + LHBM) into services.jar.

Runs strictly AFTER guest_local_lock.py. Fail-closed and idempotent:
  1. LockSettingsService.oneosGuestLockVerify: call HonorGuestFp.onPinVerified([B)V on PIN match.
  2. LockSettingsService.verifyGatekeeperPasswordHandle(JJI): call HonorGuestFp.hatForChallenge(J)[B
     before OneOSGuestLock.hat(JI)[B; return VerifyCredentialResponse with real 69B HAT when non-null.
  3. HidlToAidlSessionAdapter.<init> and setActiveGroup(ILjava/lang/String;): remap user 0 -> 90 and
     storePath -> /data/vendor_de/90/fpdata when HonorGuestFp.on().
  4. UdfpsHelper.onFingerDown / onFingerUp: when V2_3.castFrom returns null, invoke HonorGuestFp's
     IExtBiometricsFingerprint@2.2 sendCmdToHal(52 / 62) optical LHBM bridge.

Usage: honor_guest_fp.py <smali root dir>
Prints the smali_* directories it changed, one per line.
"""
import os
import re
import shutil
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
FP = "Lcom/android/server/locksettings/HonorGuestFp;"
CRED = "Lcom/android/internal/widget/LockscreenCredential;"
BUILDER = "Lcom/android/internal/widget/VerifyCredentialResponse$Builder;"
VCR = "Lcom/android/internal/widget/VerifyCredentialResponse;"

LSS_REL = os.path.join("com", "android", "server", "locksettings", "LockSettingsService.smali")
HSA_REL = os.path.join("com", "android", "server", "biometrics", "sensors", "fingerprint", "hidl",
                       "HidlToAidlSessionAdapter.smali")
HSA_CANCEL_REL = os.path.join("com", "android", "server", "biometrics", "sensors", "fingerprint", "hidl",
                              "HidlToAidlSessionAdapter$Cancellation.smali")
ARH_REL = os.path.join("com", "android", "server", "biometrics", "sensors", "fingerprint", "aidl",
                       "AidlResponseHandler.smali")
UDFPS_REL = os.path.join("com", "android", "server", "biometrics", "sensors", "fingerprint",
                         "UdfpsHelper.smali")

GL_MAGIC = "const-wide v0, 0x4f4e454f53L"
GL_HAT_CALL = "invoke-static {p1, p2, p5}, Lcom/android/server/locksettings/OneOSGuestLock;->hat(JI)[B"


def find_one(root, rel):
    hits = [os.path.join(d, f) for d, _, fs in os.walk(root) for f in fs
            if os.path.join(d, f).endswith(os.sep + rel)]
    if len(hits) != 1:
        sys.exit(f"honor_guest_fp: expected 1 {rel}, found {len(hits)}")
    return hits[0]


def smali_dir(path, root):
    return os.path.relpath(path, root).split(os.sep)[0]


def insert_before_unique(text, anchor, block, label):
    if text.count(anchor) != 1:
        sys.exit(f"honor_guest_fp: expected 1 anchor for {label}, found {text.count(anchor)}")
    idx = text.find(anchor)
    line_start = text.rfind("\n", 0, idx) + 1
    return text[:line_start] + block + text[line_start:]


def patch_lss(path):
    text = open(path, encoding="utf-8").read()
    if FP in text:
        return False
    # Hook 1: onPinVerified right before guest handle construction
    verify_block = (
        "    # honorlineage: enroll/verify throwaway gatekeeper uid 90 with matched guest PIN.\n"
        f"    invoke-virtual {{p1}}, {CRED}->getCredential()[B\n\n"
        "    move-result-object v0\n\n"
        f"    invoke-static {{v0}}, {FP}->onPinVerified([B)V\n\n"
    )
    text = insert_before_unique(text, GL_MAGIC, verify_block, "LSS onPinVerified")

    # Hook 2: real challenge-bound HAT from uid 90 before OneOSGuestLock.hat placeholder
    # verifyGatekeeperPasswordHandle(J handle=p1:p2, J challenge=p3:p4, I userId=p5)
    hat_block = (
        "    # honorlineage: mint real challenge-bound HAT for throwaway uid 90 before placeholder.\n"
        f"    invoke-static {{p3, p4}}, {FP}->hatForChallenge(J)[B\n\n"
        "    move-result-object v0\n\n"
        "    if-eqz v0, :hl_fp_placeholder\n\n"
        f"    new-instance v1, {BUILDER}\n\n"
        f"    invoke-direct {{v1}}, {BUILDER}-><init>()V\n\n"
        f"    invoke-virtual {{v1, v0}}, {BUILDER}->setGatekeeperHAT([B){BUILDER}\n\n"
        "    move-result-object v1\n\n"
        f"    invoke-virtual {{v1}}, {BUILDER}->build(){VCR}\n\n"
        "    move-result-object v1\n\n"
        "    return-object v1\n\n"
        "    :hl_fp_placeholder\n"
    )
    text = insert_before_unique(text, GL_HAT_CALL, hat_block, "LSS hatForChallenge")

    # Confirm verifyGatekeeperPasswordHandle has .locals >= 2 (guest_local_lock already ensures this)
    if not re.search(r"\.method public verifyGatekeeperPasswordHandle\(JJI\)[^\n]+\n\s*\.locals ([2-9]|\d{2,})", text):
        sys.exit("honor_guest_fp: verifyGatekeeperPasswordHandle needs .locals >= 2")

    open(path, "w", encoding="utf-8", newline="\n").write(text)
    print("honor_guest_fp: patched LockSettingsService (onPinVerified + hatForChallenge)", file=sys.stderr)
    return True


def patch_hsa(path):
    text = open(path, encoding="utf-8").read()
    if FP in text:
        return False

    # Hook 3a: remap mUserId in <init>(Supplier, int, AidlResponseHandler)
    init_anchor = "iput p2, p0, Lcom/android/server/biometrics/sensors/fingerprint/hidl/HidlToAidlSessionAdapter;->mUserId:I"
    init_block = (
        f"    invoke-static {{p2}}, {FP}->mapUser(I)I\n\n"
        "    move-result p2\n\n"
    )
    text = insert_before_unique(text, init_anchor, init_block, "HidlToAidlSessionAdapter.<init>")

    # Hook 3b: remap gid and storePath in setActiveGroup(ILjava/lang/String;)V
    sag_pat = re.compile(
        r"(\.method public setActiveGroup\(ILjava/lang/String;\)V\n\s*\.locals \d+\n)"
    )
    hits = sag_pat.findall(text)
    if len(hits) != 1:
        sys.exit(f"honor_guest_fp: expected 1 setActiveGroup header, found {len(hits)}")
    sag_block = (
        "\n    # honorlineage: redirect active group 0 -> throwaway uid 90 (/data/vendor_de/90/fpdata).\n"
        f"    invoke-static {{p1}}, {FP}->mapUser(I)I\n\n"
        "    move-result p1\n\n"
        f"    invoke-static {{p1, p2}}, {FP}->mapStorePath(ILjava/lang/String;)Ljava/lang/String;\n\n"
        "    move-result-object p2\n"
    )
    text = sag_pat.sub(lambda m: m.group(1) + sag_block, text, count=1)

    # Hook 3c: enable Honor TP fingerprint touch mode on enroll() and authenticate()
    enroll_pat = re.compile(
        r"(\.method public enroll\(Landroid/hardware/keymaster/HardwareAuthToken;\)Landroid/hardware/biometrics/common/ICancellationSignal;\n\s*\.locals \d+\n)"
    )
    if len(enroll_pat.findall(text)) != 1:
        sys.exit(f"honor_guest_fp: expected 1 enroll header, found {len(enroll_pat.findall(text))}")
    tp_on_block = (
        "\n    # honorlineage: enable Honor TP fingerprint zone touch reporting (hwSetFeatureConfig 2, \"1,1\").\n"
        "    const/4 v0, 0x1\n\n"
        f"    invoke-static {{v0}}, {FP}->setTpFpMode(Z)V\n"
    )
    text = enroll_pat.sub(lambda m: m.group(1) + tp_on_block, text, count=1)

    auth_pat = re.compile(
        r"(\.method public authenticate\(J\)Landroid/hardware/biometrics/common/ICancellationSignal;\n\s*\.locals \d+\n)"
    )
    if len(auth_pat.findall(text)) != 1:
        sys.exit(f"honor_guest_fp: expected 1 authenticate header, found {len(auth_pat.findall(text))}")
    text = auth_pat.sub(lambda m: m.group(1) + tp_on_block, text, count=1)

    open(path, "w", encoding="utf-8", newline="\n").write(text)
    print("honor_guest_fp: patched HidlToAidlSessionAdapter (<init> + setActiveGroup + enroll/authenticate TP on)", file=sys.stderr)
    return True


def patch_hsa_cancel(path):
    text = open(path, encoding="utf-8").read()
    if FP in text:
        return False

    anchor = "invoke-interface {p0}, Landroid/hardware/biometrics/fingerprint/V2_1/IBiometricsFingerprint;->cancel()I"
    if text.count(anchor) != 1:
        sys.exit(f"honor_guest_fp: expected 1 cancel() anchor, found {text.count(anchor)}")
    repl = (
        anchor
        + "\n\n"
        + "    # honorlineage: disable Honor TP FP touch mode & exit LHBM light spot on cancel.\n"
        + "    const/4 v0, 0x0\n\n"
        + f"    invoke-static {{v0}}, {FP}->setTpFpMode(Z)V\n\n"
        + f"    invoke-static {{}}, {FP}->onFingerUp()V"
    )
    text = text.replace(anchor, repl, 1)
    open(path, "w", encoding="utf-8", newline="\n").write(text)
    print("honor_guest_fp: patched HidlToAidlSessionAdapter$Cancellation (cancel -> TP off + LHBM exit)", file=sys.stderr)
    return True


def patch_arh(path):
    text = open(path, encoding="utf-8").read()
    changed = False

    if f"{FP}->setTpFpMode(Z)V" not in text:
        tp_off_block = (
            "\n    # honorlineage: disable Honor TP FP touch mode & exit LHBM light spot.\n"
            "    const/4 v0, 0x0\n\n"
            f"    invoke-static {{v0}}, {FP}->setTpFpMode(Z)V\n\n"
            f"    invoke-static {{}}, {FP}->onFingerUp()V\n"
        )

        auth_ok_pat = re.compile(
            r"(\.method public onAuthenticationSucceeded\(ILandroid/hardware/keymaster/HardwareAuthToken;\)V\n\s*\.locals \d+\n)"
        )
        if len(auth_ok_pat.findall(text)) != 1:
            sys.exit(f"honor_guest_fp: expected 1 onAuthenticationSucceeded header, found {len(auth_ok_pat.findall(text))}")
        text = auth_ok_pat.sub(lambda m: m.group(1) + tp_off_block, text, count=1)

        enroll_prog_pat = re.compile(
            r"(\.method public onEnrollmentProgress\(II\)V\n\s*\.locals \d+\n)"
        )
        if len(enroll_prog_pat.findall(text)) != 1:
            sys.exit(f"honor_guest_fp: expected 1 onEnrollmentProgress header, found {len(enroll_prog_pat.findall(text))}")
        enroll_done_block = (
            "\n    # honorlineage: disable Honor TP FP touch mode & exit LHBM light spot when remaining == 0.\n"
            "    if-nez p2, :hl_fp_enroll_more\n\n"
            "    const/4 v0, 0x0\n\n"
            f"    invoke-static {{v0}}, {FP}->setTpFpMode(Z)V\n\n"
            f"    invoke-static {{}}, {FP}->onFingerUp()V\n\n"
            "    :hl_fp_enroll_more\n"
        )
        text = enroll_prog_pat.sub(lambda m: m.group(1) + enroll_done_block, text, count=1)

        on_err_pat = re.compile(
            r"(\.method public onError\(II\)V\n\s*\.locals \d+\n)"
        )
        if len(on_err_pat.findall(text)) != 1:
            sys.exit(f"honor_guest_fp: expected 1 onError(II)V header, found {len(on_err_pat.findall(text))}")
        text = on_err_pat.sub(lambda m: m.group(1) + tp_off_block, text, count=1)
        changed = True

    if f"{FP}->onAcquired(II)V" not in text:
        acq_pat = re.compile(
            r"(\.method public onAcquired\(II\)V\n\s*\.locals 2\n)"
        )
        if len(acq_pat.findall(text)) != 1:
            sys.exit(f"honor_guest_fp: expected 1 onAcquired(II)V header, found {len(acq_pat.findall(text))}")
        acq_block = (
            "\n    # honorlineage: disarm udfp_enable before waking screen on 1105; re-arm on 1103.\n"
            f"    invoke-static {{p1, p2}}, {FP}->onAcquired(II)V\n"
        )
        text = acq_pat.sub(lambda m: m.group(1) + acq_block, text, count=1)
        changed = True

    if not changed:
        return False

    open(path, "w", encoding="utf-8", newline="\n").write(text)
    print("honor_guest_fp: patched AidlResponseHandler (authOk/enrollDone/onError/onAcquired)", file=sys.stderr)
    return True


def patch_udfps(path):
    text = open(path, encoding="utf-8").read()
    if FP in text:
        return False

    down_anchor = 'const-string/jumbo p0, "onFingerDown | failed to cast the HIDL to V2_3"\n\n    invoke-static {v0, p0}, Landroid/util/Slog;->v(Ljava/lang/String;Ljava/lang/String;)I\n\n    return-void'
    down_repl = (
        f"invoke-static {{}}, {FP}->onFingerDown()V\n\n    return-void"
    )
    if text.count(down_anchor) != 1:
        sys.exit(f"honor_guest_fp: expected 1 UdfpsHelper.onFingerDown anchor, found {text.count(down_anchor)}")
    text = text.replace(down_anchor, down_repl, 1)

    up_anchor = 'const-string/jumbo p0, "onFingerUp | failed to cast the HIDL to V2_3"\n\n    invoke-static {v0, p0}, Landroid/util/Slog;->v(Ljava/lang/String;Ljava/lang/String;)I\n\n    return-void'
    up_repl = (
        f"invoke-static {{}}, {FP}->onFingerUp()V\n\n    return-void"
    )
    if text.count(up_anchor) != 1:
        sys.exit(f"honor_guest_fp: expected 1 UdfpsHelper.onFingerUp anchor, found {text.count(up_anchor)}")
    text = text.replace(up_anchor, up_repl, 1)

    open(path, "w", encoding="utf-8", newline="\n").write(text)
    print("honor_guest_fp: patched UdfpsHelper (onFingerDown/onFingerUp -> sendCmdToHal 52/62)", file=sys.stderr)
    return True


def main(root, helper_src=None):
    lss = find_one(root, LSS_REL)
    hsa = find_one(root, HSA_REL)
    hsa_cancel = find_one(root, HSA_CANCEL_REL)
    arh = find_one(root, ARH_REL)
    udfps = find_one(root, UDFPS_REL)

    if helper_src is None:
        helper_src = os.path.join(HERE, "HonorGuestFp.smali")
    if not os.path.isfile(helper_src):
        sys.exit(f"honor_guest_fp: missing helper {helper_src}")

    changed = set()
    helper_dst = os.path.join(os.path.dirname(lss), "HonorGuestFp.smali")
    shutil.copyfile(helper_src, helper_dst)
    changed.add(smali_dir(helper_dst, root))

    if patch_lss(lss):
        changed.add(smali_dir(lss, root))
    if patch_hsa(hsa):
        changed.add(smali_dir(hsa, root))
    if patch_hsa_cancel(hsa_cancel):
        changed.add(smali_dir(hsa_cancel, root))
    if patch_arh(arh):
        changed.add(smali_dir(arh, root))
    if patch_udfps(udfps):
        changed.add(smali_dir(udfps, root))

    for d in sorted(changed):
        print(d)


if __name__ == "__main__":
    if len(sys.argv) not in (2, 3):
        sys.exit("Usage: honor_guest_fp.py <smali root dir> [helper smali]")
    main(sys.argv[1], sys.argv[2] if len(sys.argv) == 3 else None)
