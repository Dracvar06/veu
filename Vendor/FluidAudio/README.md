# FluidAudio, cut down for Veu

The offline speaker separation of [FluidAudio](https://github.com/FluidInference/FluidAudio) 0.18.5 (Apache License 2.0, see `LICENSE`).

Changed for Veu: everything else was removed (speech recognition, speech synthesis, streaming), and so was its model downloader.
Veu loads the models itself (`Sources/Veu/Speakers.swift`). `BlasIndex.swift` throws a different error type. Nothing here uses the network.

It includes fastcluster (`fastcluster-LICENSE.md`) and a port of VBx (`vbx-LICENSE.md`). The voice models aren't in this repository: see
`voice-models-NOTICE.md` for who made them (pyannote, WeSpeaker, BUT Speech@FIT, Fluid Inference; CC BY 4.0, converted to Core ML).
