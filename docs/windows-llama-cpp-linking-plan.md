# Windows llama.cpp linking plan (turn 13)

Status: `PLANNED` / not linked. No Windows build has been made here. Linux tests are not Windows
evidence. This plan describes how a linked build would be produced on a real Windows x64 PC.

## 1. Crate and source

- Crate: `llama-cpp-2` (safe Rust wrapper) with its build crate `llama-cpp-sys-2`. Both are MIT
  licensed; add their notice to `THIRD_PARTY_NOTICES.md` before shipping.
- Source: vendored fixed llama.cpp commit inside `llama-cpp-sys-2`, or a pinned git revision of
  `llama-cpp-2` in `windows/poki-inference/Cargo.toml`. Do not download a prebuilt llama.cpp
  binary from an unknown place.
- Where: `windows/poki-inference` gets an optional dependency behind its existing `llama-cpp`
  feature, so `poki-core` and `poki-cli` still build without the backend.
- Model format: GGUF only. Model files stay outside the installer, in the model store, with
  their own license and hash record. Do not bundle model weights.

## 2. Features and backends

| Backend | Cargo feature (plan) | Native build flags | Needs at build time |
|---|---|---|---|
| CPU (baseline) | `llama-cpp` | `GGML_NATIVE=OFF`, `GGML_AVX2=ON`, `GGML_FMA=ON`, `GGML_F16C=ON` on x64 | MSVC 2022 x64 toolchain, CMake, Ninja |
| NVIDIA GPU | `llama-cpp`, `llama-cuda` | `GGML_CUDA=ON`, `CMAKE_CUDA_ARCHITECTURES="75;86;89"` (pick at least the target card), `GGML_CUBLAS=ON` | CUDA Toolkit 12.x, MSVC matching CUDA |
| AMD / Intel GPU | `llama-cpp`, `llama-vulkan` | `GGML_VULKAN=ON`, `GGML_VULKAN_SHADERS_GEN_TOOLCHAIN` pointing at the Vulkan SDK `glslc` | Vulkan SDK 1.3.x |
| CPU-only fallback | `llama-cpp` | CPU row above, no GPU feature | No GPU SDK |

Rules:
- One portable ZIP carries one backend set. Start with CPU-only as the honest default. CUDA and
  Vulkan are separate artifacts with separate names (for example `Poki-Portable-cpu.zip`,
  `Poki-Portable-cuda.zip`), or one artifact with clear backend selection at runtime. Do not mix
  untested GPU DLLs into the CPU package.
- `windows/poki-inference` must keep reporting `NotAvailable` when the `llama-cpp` feature is off.
  Enabling the feature does not fake load or generation.
- Hardware selection uses existing `poki-core::hardware::recommend()`: NVIDIA 4 GiB+ -> CUDA,
  AMD/Intel 4 GiB+ -> Vulkan, else CPU. If the selected DLL fails to load, fall back to CPU and
  say so in diagnostics; never silently claim GPU speed.
- Keep `poki-cli math` and all non-inference commands working with or without the feature.

## 3. Build flags (planned MSVC x64 command shape)

Run from a VS 2022 x64 Native Tools prompt on Windows:

```powershell
$env:CMAKE_GENERATOR = "Ninja"
$env:LLAMA_CPP_USE_SYSTEM_CMAKE = "0"
# CPU build
$env:CMAKE_ARGS = "-DGGML_NATIVE=OFF -DGGML_AVX2=ON -DGGML_FMA=ON -DGGML_F16C=ON -DGGML_OPENMP=ON"
cargo build --release --manifest-path windows/poki-inference/Cargo.toml --features llama-cpp
# CUDA build
$env:CMAKE_ARGS = "-DGGML_CUDA=ON -DGGML_NATIVE=OFF -DCMAKE_CUDA_ARCHITECTURES=75;86;89"
$env:CUDACXX = "C:\Program Files\NVIDIA GPU Computing Toolkit\CUDA\v12.x\bin\nvcc.exe"
# Vulkan build
$env:CMAKE_ARGS = "-DGGML_VULKAN=ON -DGGML_NATIVE=OFF"
```

Exact environment variable names are owned by `llama-cpp-sys-2`; check the pinned crate version's
`README` before building and record the versions used in `BUILD-INFO.txt`.

## 4. Where DLLs go in `Poki-Portable.zip`

All runtime DLLs go in the root of the ZIP, next to `Poki.exe` (the same folder as the app):

- CPU: `llama.dll`, `ggml.dll`, `ggml-base.dll`, `ggml-cpu.dll` (names depend on the pinned
  llama.cpp version; include every `.dll` the build copies to the output folder).
- CUDA: the CPU set plus `ggml-cuda.dll`, and the CUDA runtime DLLs the build links dynamically
  (for example `cudart64_12.dll`, `cublas64_12.dll`, `cublasLt64_12.dll`) unless statically linked.
- Vulkan: the CPU set plus `ggml-vulkan.dll`. The Vulkan loader `vulkan-1.dll` normally comes from
  the GPU driver; do not bundle a system loader unless licensing and compatibility are reviewed.
- `LLAMA-BACKEND.txt` in the ZIP states what was copied or that llama.cpp is NOT linked.
- `Poki.exe` must not depend on a compiler runtime missing from the package or the installer; the
  MSVC 2015-2022 x64 runtime is installed by `Poki-Setup.exe`.

`windows/scripts/package-portable.ps1` copies `dist/windows/runtime-dlls/*.dll` when that folder
exists, fails if it is empty, and otherwise writes the honest not-linked note. `Poki-Setup.exe`
packaging fails loudly when Inno Setup 6, the WebView2 bootstrapper, or the MSVC runtime
redistributable is missing, and its Inno Setup script installs both prerequisites.

## 5. Unverified without a Windows PC

- Compiling `llama-cpp-2` / `llama-cpp-sys-2` with MSVC and the exact flags above.
- The real DLL filenames for the pinned llama.cpp revision and whether OpenMP runtime DLLs are
  also needed.
- Loading the DLLs from `Poki.exe`, backend selection, fallback to CPU, and memory/VRAM numbers.
- GGUF model loading, context size, tool templates, latency, tok/s and cancellation on real GPU
  drivers (NVIDIA CUDA, AMD/Intel Vulkan).
- Inno Setup build of `Poki-Setup.exe` and prerequisite installation order/reboot behaviour.
- Any hash/signature check of downloaded DLLs and the final third-party notice review.
