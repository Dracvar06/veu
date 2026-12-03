# Third-party software in Veu.app

The release build bundles these libraries inside `Veu.app/Contents/Frameworks`.

| Library | License | Source |
|---|---|---|
| whisper.cpp (`libwhisper`) | MIT | https://github.com/ggml-org/whisper.cpp |
| ggml (`libggml`, `libggml-base`, Metal/CPU/BLAS backends) | MIT | https://github.com/ggml-org/ggml |
| LLVM OpenMP runtime (`libomp`) | Apache License 2.0 with LLVM Exceptions | https://github.com/llvm/llvm-project/tree/main/openmp |

Downloaded at first run, not bundled:

| Model | License | Source |
|---|---|---|
| Whisper large-v3-turbo (ggml format) | MIT (OpenAI Whisper) | https://huggingface.co/ggerganov/whisper.cpp |

Optional and installed separately by the user: [Ollama](https://ollama.com) (MIT) and any model the user chooses, under that model's own license.

## whisper.cpp and ggml (MIT)

```
MIT License

Copyright (c) 2023-2026 The ggml authors

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

## LLVM OpenMP runtime

Licensed under the Apache License v2.0 with LLVM Exceptions.
See https://llvm.org/LICENSE.txt for the full text.

## FluidAudio (cut down), fastcluster, VBx

`Vendor/FluidAudio` is part of FluidAudio 0.18.5 by Fluid Inference, Apache License 2.0, changed as its README says. It includes fastcluster
and a port of VBx. The licence texts are in that folder, and in the app under `Contents/Resources/Licenses`.

## Voice models (downloaded only if you turn on "Mark who is speaking")

speaker-diarization-coreml by Fluid Inference, Core ML conversions of pyannote's speaker-diarization-community-1 with WeSpeaker embeddings and
PLDA parameters from BUT Speech@FIT. CC BY 4.0 (https://creativecommons.org/licenses/by/4.0/).
