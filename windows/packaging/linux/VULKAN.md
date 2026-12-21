# Hlas for Linux with Vulkan

The 0.8 preview packages include a CPU executable and, when its build succeeds,
a Vulkan executable. The launcher checks for a usable device node, then runs a
short GPU probe without forwarding any user arguments. A missing loader, an
unsuccessful probe or a timeout selects CPU. A model initialization error on
GPU or a recoverable inference error (including state allocation) retries
the same audio on CPU once. The replacement CPU context stays cached until
unloaded. An already running instance receives toggle, cancel and recovery
commands without a GPU probe. To bypass probing, start Hlas with
`HLAS_CPU_ONLY=1`. Restart Hlas for this change to take effect.

## Building

Use the SDK version pinned in the Linux workflow. The compiler must support
`GL_KHR_cooperative_matrix`. Set `HLAS_GLSLC` to the absolute path of the SDK
compiler to override the SDK location or PATH. CI checks the shader and
the feature flag in the generated build. Actual GPU acceleration also
depends on the card and driver.

## Standalone GPU tarball

For x64 Ubuntu 22.04+ and Debian 12+. Local inference needs AVX2, FMA and F16C.
This is a separate build, not a second Debian package. It shares the settings,
keys and models of the CPU version; quit that version before starting this one.

Install the system Vulkan loader (`libvulkan1`) and a Vulkan-capable GPU driver
(Mesa's `mesa-vulkan-drivers` for supported AMD/Intel hardware, or your NVIDIA
driver). ALSA (`libasound2` on 22.04/Debian 12, `libasound2t64` on 24.04+),
`libstdc++6` and `libgcc-s1` are also required. Do not copy the SDK
from the build machine or replace the system glibc.

Extract `Hlas-linux-x64-vulkan.tar.gz` into a directory you own, then run:

```bash
cd hlas-linux-x64-vulkan
./hlas --download-model
./hlas
```

Set a desktop keyboard shortcut to the absolute path followed by `--toggle`,
for example `/home/you/Applications/hlas-linux-x64-vulkan/hlas --toggle`. GNOME needs the
AppIndicator extension for the tray. On the first Wayland portal dialog, enable
**Remember This Selection**. Run `./hlas --set-key groq` (or `openai`, `gemini`
or `hlascloud`), paste the key on stdin, then press Enter and Ctrl+D.

Driver support and GPU performance vary. The standalone GPU tarball requires
a Vulkan loader. Use the standard packages for the CPU fallback.
