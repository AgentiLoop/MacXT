# Protecting a macOS `.app` Bundle Before Signing, Notarizing & Stapling

This document describes how to layer **symbol stripping**, **string encryption**, and **control-flow obfuscation** into your build pipeline *before* running `codesign`, so the finished bundle still passes Apple's notarization service and can be stapled.

## Why notarization constrains the approach

Apple's notarization service scans your binary for malware and enforces Hardened Runtime rules. Because of that, **full-binary packers often break notarization** — they wrap or encrypt the whole executable and decrypt it at launch, which the scanner cannot inspect.

Instead, use **build-time obfuscation tools** that leave valid Mach-O headers intact while scrambling the internal logic.

---

## 1. Recommended Pre-Signing Hardening Pipeline

Run these steps **in order**, before you sign with your Developer ID certificate:

### Step 1 — Strip debug symbols (Xcode Build Settings)

- Set **Strip Style** to **All Symbols** (or **Non-Global Symbols** if you export dynamic library interfaces).
- Set **Deployment Postprocessing** and **Strip Linked Product** to **Yes**.

This removes human-readable Swift mangled names (`_$s...`) from the binary's symbol table, so disassemblers only see raw memory addresses.

### Step 2 — Encrypt sensitive strings & secrets

Plaintext API keys, license URLs, and error messages are the easiest things for a reverser to find using the `strings` command.

Integrate a build-time tool like **Swift Confidential** to encrypt literals with AES/ChaCha20 at compile time and decrypt them in memory only when accessed.

### Step 3 — Obfuscate Swift logic & control flow

- **Commercial:** Tools like **iXGuard** or **Wibu-Systems AxProtector** transform Swift/LLVM bitcode to flatten control flow, insert opaque predicates, and add anti-debugging checks — all while keeping the Mach-O binary compatible with Apple's notarization scanner.
- **Open-Source:** Tools like **SwiftShield** rename your internal Swift classes, structs, and methods to random strings before compilation.

---

## 2. Notarization Gotchas for Protected `.app` Bundles

### Avoid `allow-unsigned-executable-memory`

Notarization requires the Hardened Runtime (`codesign --options runtime`). If you use a binary packer that decrypts machine code into writable memory at runtime, Apple will flag or reject it unless you add the `com.apple.security.cs.allow-unsigned-executable-memory` entitlement — which heavily weakens security and triggers extra scrutiny.

**Stick to compile-time obfuscators instead.**

### Sign inside-out

If you embed any helper tools, frameworks, or dylibs inside `MyApp.app/Contents/`, apply your obfuscation to each one first, sign the inner components individually, and sign the outer `.app` bundle last — before submitting to `notarytool` and running `xcrun stapler staple`.

---

## Checklist

1. ☐ Configure symbol stripping (Strip Style, Deployment Postprocessing, Strip Linked Product)
2. ☐ Encrypt sensitive string literals at build time
3. ☐ Apply control-flow / identifier obfuscation to each binary
4. ☐ Obfuscate embedded helpers, frameworks, and dylibs individually
5. ☐ Sign the inner components individually (inside-out)
6. ☐ Sign the outer `.app` bundle last
7. ☐ Submit with `notarytool`
8. ☐ Staple with `xcrun stapler staple`

## Which piece are you protecting?

The specific part of the `.app` bundle you're most concerned about protecting — **license/payment checks**, **proprietary algorithms**, or **embedded assets/ML models** — determines the best way to lock that specific piece down.
