# Offline file and media fixtures

These synthetic checks cover file metadata and grants, picker ownership, staging and cancellation, microphone framing, and independent sound and microphone decisions. The iPhone and iPad cases share Swift policy code. The Galaxy cases use JVM policies and picker fakes. Real permissions, pickers, connections, hardware and OS audio routing remain outside this scope.

Use macOS with Xcode Swift in Swift 5 mode, Python 3.9+, a local JDK with Java 17 support and Kotlin/JVM 2.2.10. Supply the repository roots for the Mac draft at `83d71079d9c6d088bc35e013575c0fa436aaed7c` and mobile draft at `df6e997574eeeb04acf7420a87ebb2dccdad78cb`. Run from this directory.

```sh
python3 run.py "$MAC_ROOT" "$MOBILE_ROOT" "$WORK"
```

Use a new path under an existing directory outside both source trees, or an empty directory you own with mode 0700. The driver keeps the work directory, compiler outputs and synthetic input. Each invocation needs a fresh directory.

Set `KOTLINC` to an executable path to use a local compiler wrapper. By default the compiler embeds the runtime with `-include-runtime`. Set `KOTLIN_STDLIB` to the matching local standard library JAR to compile without that flag and launch with an explicit Java classpath. No dependency installation or download is needed.

Only work copies change. The driver substitutes Foundation and stand-ins for UIKit, redirects the stager into the work directory and compiles Swift handlers together with the protocol sources. For JVM media it extracts the UUID validator companion from the pinned transport source, avoiding Android and coroutine dependencies. The six exchanges relay synthetic events over local pipes. A failed check exits nonzero.
