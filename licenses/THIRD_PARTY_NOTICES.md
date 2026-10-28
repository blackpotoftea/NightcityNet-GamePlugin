# Third-party notices — NightCityNet

NightCityNet redistributes and/or links the third-party components listed below. Each is the property
of its respective owner and is used under the license named. Full license texts for the redistributed
binaries are in this folder (`onnxruntime-LICENSE.txt`, `ladybugdb-LICENSE.txt`, `FatelessAiEngine-LICENSE.txt`, `ffmpeg-LGPL-2.1.txt`); the MIT, Apache 2.0, BSD 3-Clause and ISC
texts referenced by several components are reproduced in full at the end of this file.

This file is generated/maintained by hand alongside `deploy.ps1`; if a shipped dependency changes,
update it here. Nothing below is authored by NightCityNet itself. RedFS is a separate project by
the same author, listed because it ships inside `NightCityNet.dll` under its own license.

---

## Shipped as binaries (in the deployed mod)

| Component | Version | Role | License | Copyright |
|-----------|---------|------|---------|-----------|
| **ONNX Runtime** (`stt/onnxruntime_fateless.dll`, `stt/onnxruntime_providers_shared.dll`) | 1.31.0 | Runs the sentence-embedding model in-process, and SkyrimNet's voice-activity model | MIT | © Microsoft Corporation |
| **whisper.cpp / ggml** (`stt/whisper.dll`, `ggml.dll`, `ggml-base.dll`, `ggml-cpu.dll`, `ggml-vulkan.dll`, `ggml-cuda.dll`) | 1.9.5 | Local speech-to-text (`stt.backend = local`) | MIT | © The ggml authors |
| **FatelessAiEngine** (`stt/FatelessAiEngine.dll`) | SkyrimNet `dev` @ b44a74cff | SkyrimNet's engine: whisper, Silero VAD and microphone capture for local speech-to-text, the LLM calls, Pocket TTS | Proprietary — FatelessAiEngine.dll Binary License (`FatelessAiEngine-LICENSE.txt`); redistributed unmodified | © 2026 MinLL |
| **FFmpeg** (`stt/avcodec-62.dll`, `avformat-62.dll`, `avutil-60.dll`, `swresample-6.dll`, `avfilter-11.dll`) | 8.1.2 | Decodes the voice samples the engine's TTS clones from | LGPL-2.1-or-later (`ffmpeg-LGPL-2.1.txt`); unmodified vcpkg build, source at ffmpeg.org | © the FFmpeg developers |
| **all-MiniLM-L6-v2** (`data/models/…/model.onnx`, `vocab.txt`) | — | The sentence-embedding model + its WordPiece vocab | Apache-2.0 | © Nils Reimers / UKPLab (sentence-transformers); ONNX export © Xenova; vocab from Google BERT (bert-base-uncased) |
| **LadybugDB / Kùzu** (`lbug_shared.dll`) | 0.18.2 | Embedded graph fact store | MIT | © 2022–2025 Kùzu Inc. |
| **SQLite** (`sqlite3.dll`) | vcpkg | Per-NPC memory database | Public Domain | (public domain — see blessing below) |
| **OpenSSL** (`libssl-3-x64.dll`, `libcrypto-3-x64.dll`) | 3.x (vcpkg) | TLS for LLM / Inworld HTTPS | Apache-2.0 | © The OpenSSL Project Authors |

## Compiled into `NightCityNet.dll` (statically linked)

| Component | Role | License | Copyright |
|-----------|------|---------|-----------|
| **nlohmann/json** | JSON parsing throughout | MIT | © Niels Lohmann |
| **cpp-httplib** | HTTP client for LLM / TTS | MIT | © Yuji Hirose |
| **inja** | Prompt template rendering | MIT | © Lars Berscheid (pantor) |
| **usearch** | Vector index (POI/name recall) | Apache-2.0 | © Ash Vardanian / Unum |
| **miniaudio** | Positional TTS playback | Public Domain / MIT-0 | © David Reid (mackron) |
| **DirectXTex** | DXGI format conversion + ordered dither for the RTT readback | MIT | © Microsoft Corporation |
| **vgmstream** (4 files: Wwise Vorbis coding + codebooks) | Decodes Wwise `.wem` voice lines in-process | ISC | © 2008–2025 Adam Gashlin, Fastelbja, Ronny Elfert, bnnm et al; portions © others — see `native/extern/vgmstream/COPYING` |
| **libogg** | Ogg bitstream support for the wem decoder | BSD-3-Clause | © 2002 Xiph.org Foundation |
| **libvorbis** | Vorbis decoding for the wem decoder | BSD-3-Clause | © 2002–2020 Xiph.org Foundation |
| **RedFS** | Reads the player's own `.archive` depot at runtime | MIT | © 2026 blackpotoftea (separate project, same author) |
| **miniz** 3.0.2 | Writes the panel's bug report zip | MIT | © 2013–2014 RAD Game Tools and Valve Software; © 2010–2014 Rich Geldreich and Tenacious Software LLC |
| **yaml-cpp** 0.9.0 | Reads trigger files, ours and other mods' | MIT | © 2008–2015 Jesse Beder |

## Bundled Lua (in the CET mod folder, `lib/`)

| File | Role | License | Copyright |
|------|------|---------|-----------|
| `Cron.lua`, `GameSession.lua` | Timers + co-save session hooks | MIT | © psiberx |
| `json.lua` | Lua JSON (CET side) | MIT | © rxi |

## Bundled JavaScript (the debug panel, `data/web/vendor/`)

Committed, never fetched: the panel is served from a DLL inside a game that is often offline, so a
CDN `<script>` would break the debug tool exactly when it is needed (`web/vendor/README.md`).

| File | Version | Role | License | Copyright |
|------|---------|------|---------|-----------|
| `codemirror.js`, `codemirror.css` | 5.65.16 | The Prompts tab's editor | MIT | © Marijn Haverbeke and others |
| `mode-inja.js` | — | **Our fork** of CodeMirror 5's `mode/jinja2/jinja2.js`, for the Inja dialect. Three divergences, listed in the file header | MIT | © Marijn Haverbeke and others; modifications by NightCityNet |
| `marked.esm.js` | 18.0.14 | The player wiki's markdown renderer (`web/wiki/`) | MIT, plus Gruber's Markdown BSD-style notice — verbatim in `marked-LICENSE.txt` | © MarkedJS; © Christopher Jeffrey; Markdown © John Gruber |
| `driver.esm.js`, `driver.css` | 1.8.0 | The panel tour after the first-run tutorial (`web/tutorial/tour.js`) | MIT — verbatim in `driverjs-LICENSE.txt` | © Kamran Ahmed |

## Shipped DATA (in the deployed mod, `data/`)

Not code. These are databases and derived works, and the licence follows the DATA, which is easy to
forget once it has been baked into a `.json` nobody opens.

| File | Role | Source | License |
|------|------|--------|---------|
| `data/road_map.json` | The city's streets, names, one-way and footpaths — the map and the router's graph | **Night City Navigator** (`https://nightcitynavigator.com/`) + CDPR `maxSpeed` | **ODbL 1.0** |
| `data/map_layers.json` | Water, rail/monorail, buildings, cliffs, **26 named district polygons**, named amenities | **Night City Navigator** | **ODbL 1.0** |
| `data/osm_fit.json` | The lon/lat → game-metres transform fitted between the two | derived | — |
| `data/map.png`, `build/map.svg` | Rendered maps | derived from the above | ODbL (Produced Work) |
| `data/game_lanes.json`, `data/poi_grid.bin`, `data/regions.bin` | Lane speeds, POI index, region boxes | CDPR game archives | game content — see below |

### Night City Navigator — ODbL 1.0

> Contains information from **Night City Navigator** (<https://nightcitynavigator.com/>),
> available under the **Open Database License** (<https://opendatacommons.org/licenses/odbl/1-0/>).
> © Night City Navigator and contributors.

An openstreetmap-website deployment holding a hand-mapped Night City. It supplies what CDPR's data
cannot: **street names, connected topology, one-way tagging, footpaths, and the named district
outlines.** The full local copy is vendored at `third_party/nightcitynavigator/` — see its
`ATTRIBUTION.md`.

**ODbL is SHARE-ALIKE, and that is the part to remember.** A database derived from it inherits the
licence and the attribution requirement. `road_map.json` and `map_layers.json` are derived
databases. A rendered map is a *Produced Work* and may be licensed freely, but must still carry the
credit above.

**Ask the author before shipping.** The licence permits reuse; courtesy is a separate thing, and this
project already extends it elsewhere (the ELM apartment coordinates).

### CDPR game data

`game_lanes.json`, `poi_grid.bin`, `regions.bin`, the facial and workspot bakes and the schedule
tables are all extracted from the player's own installed copy of Cyberpunk 2077 by the tools in
`tools/`. They are game content owned by **CD PROJEKT RED**, redistributed here only as derived
indices for a mod that cannot run without the game.

---

## Build-time only (NOT redistributed)

| Component | Role | License |
|-----------|------|---------|
| **RED4ext.SDK** | Plugin ABI headers | MIT (© WopsS) |
| **Cyberpunk 2077 IO Suite** (WolvenKit's Blender add-on, <https://github.com/WolvenKit/Cyberpunk-Blender-add-on>) | Verification reference ONLY. `tools/vendor/cp77_facial/` is vendored so `tools/facial_solve_ref.py` can emit `facial_golden.tsv`, which `test_facial` diffs our own `facial/FacialSolver.cpp` against. No code is copied or translated from it, and `deploy.ps1` never ships `tools/` | GPL-3.0-or-later (© WolvenKit contributors) |
| **CodeMirror 5 runmode addon** (`web/tests/runmode.node.cjs`) | Drives the Inja syntax mode headlessly in `web/tests/test_inja_mode.mjs`. Two documented changes; `deploy.ps1` excludes `web\tests\`, so it never ships | MIT (© Marijn Haverbeke and others) |
| model2vec / onnxruntime (pip), tokenizers, huggingface_hub | Offline embedding bake-off (`tools/poi_embed_eval.py`) | MIT / Apache-2.0 |

Note on the model: **all-MiniLM-L6-v2** is distributed by its authors under Apache-2.0 and is
redistributable. The ONNX build shipped here is Xenova's conversion; the tokenizer vocabulary is the
`bert-base-uncased` WordPiece vocab that the sentence-transformers checkpoint ships. No model weights
were trained or modified by NightCityNet.

---

## MIT License

The following components are licensed under the MIT License: ONNX Runtime (© Microsoft Corporation),
LadybugDB/Kùzu (© 2022–2025 Kùzu Inc.), nlohmann/json (© Niels Lohmann),
cpp-httplib (© Yuji Hirose), inja (© Lars Berscheid), whisper.cpp and ggml (© The ggml authors), Cron.lua/GameSession.lua (© psiberx),
json.lua (© rxi), RED4ext.SDK (© WopsS), DirectXTex (© Microsoft Corporation),
RedFS (© 2026 blackpotoftea), miniz (© RAD Game Tools and Valve Software, © Rich Geldreich), yaml-cpp (© Jesse Beder), marked (© MarkedJS, © Christopher Jeffrey), Driver.js (© Kamran Ahmed).
Verbatim MIT texts are in `onnxruntime-LICENSE.txt`, `ladybugdb-LICENSE.txt`, `marked-LICENSE.txt` and
`driverjs-LICENSE.txt`.

```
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

## SQLite — Public Domain

> The author disclaims copyright to this source code. In place of a legal notice, here is a blessing:
> May you do good and not evil. May you find forgiveness for yourself and forgive others.
> May you share freely, never taking more than you give.

## BSD 3-Clause License

libogg (© 2002 Xiph.org Foundation) and libvorbis (© 2002–2020 Xiph.org Foundation) are compiled into
`NightCityNet.dll` as part of the wem decoder. Their license requires this notice to be reproduced in
binary redistributions; verbatim COPYING files are in each upstream checkout under `native/extern/`.

```
Redistribution and use in source and binary forms, with or without
modification, are permitted provided that the following conditions
are met:

- Redistributions of source code must retain the above copyright
notice, this list of conditions and the following disclaimer.

- Redistributions in binary form must reproduce the above copyright
notice, this list of conditions and the following disclaimer in the
documentation and/or other materials provided with the distribution.

- Neither the name of the Xiph.org Foundation nor the names of its
contributors may be used to endorse or promote products derived from
this software without specific prior written permission.

THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS
``AS IS'' AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT
LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR
A PARTICULAR PURPOSE ARE DISCLAIMED.  IN NO EVENT SHALL THE FOUNDATION
OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL,
SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT
LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE,
DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY
THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
(INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
```

## ISC License

vgmstream is compiled into `NightCityNet.dll` -- four files only, the Wwise Vorbis coding path and
its codebooks. Copyright is held by many contributors with several `Portions Copyright` holders; the
authoritative list is `native/extern/vgmstream/COPYING`.

```
Copyright (c) 2008-2025 Adam Gashlin, Fastelbja, Ronny Elfert, bnnm,
                        Christopher Snowhill, NicknineTheEagle, bxaimc,
                        Thealexbarney, CyberBotX, EdnessP, et al

Permission to use, copy, modify, and distribute this software for any
purpose with or without fee is hereby granted, provided that the above
copyright notice and this permission notice appear in all copies.

THE SOFTWARE IS PROVIDED "AS IS" AND THE AUTHOR DISCLAIMS ALL WARRANTIES
WITH REGARD TO THIS SOFTWARE INCLUDING ALL IMPLIED WARRANTIES OF
MERCHANTABILITY AND FITNESS. IN NO EVENT SHALL THE AUTHOR BE LIABLE FOR
ANY SPECIAL, DIRECT, INDIRECT, OR CONSEQUENTIAL DAMAGES OR ANY DAMAGES
WHATSOEVER RESULTING FROM LOSS OF USE, DATA OR PROFITS, WHETHER IN AN
ACTION OF CONTRACT, NEGLIGENCE OR OTHER TORTIOUS ACTION, ARISING OUT OF
OR IN CONNECTION WITH THE USE OR PERFORMANCE OF THIS SOFTWARE.
```

## Apache License 2.0

The following components are licensed under the Apache License, Version 2.0: the all-MiniLM-L6-v2 model,
OpenSSL, and usearch. You may obtain a copy of the License at http://www.apache.org/licenses/LICENSE-2.0.
Unless required by applicable law or agreed to in writing, software distributed under the License is
distributed on an "AS IS" BASIS, WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or
implied. See the License for the specific language governing permissions and limitations. The full text
follows:

```
                                 Apache License
                           Version 2.0, January 2004
                        http://www.apache.org/licenses/

   TERMS AND CONDITIONS FOR USE, REPRODUCTION, AND DISTRIBUTION

   1. Definitions.

      "License" shall mean the terms and conditions for use, reproduction,
      and distribution as defined by Sections 1 through 9 of this document.

      "Licensor" shall mean the copyright owner or entity authorized by
      the copyright owner that is granting the License.

      "Legal Entity" shall mean the union of the acting entity and all
      other entities that control, are controlled by, or are under common
      control with that entity. For the purposes of this definition,
      "control" means (i) the power, direct or indirect, to cause the
      direction or management of such entity, whether by contract or
      otherwise, or (ii) ownership of fifty percent (50%) or more of the
      outstanding shares, or (iii) beneficial ownership of such entity.

      "You" (or "Your") shall mean an individual or Legal Entity
      exercising permissions granted by this License.

      "Source" form shall mean the preferred form for making modifications,
      including but not limited to software source code, documentation
      source, and configuration files.

      "Object" form shall mean any form resulting from mechanical
      transformation or translation of a Source form, including but
      not limited to compiled object code, generated documentation,
      and conversions to other media types.

      "Work" shall mean the work of authorship, whether in Source or
      Object form, made available under the License, as indicated by a
      copyright notice that is included in or attached to the work
      (an example is provided in the Appendix below).

      "Derivative Works" shall mean any work, whether in Source or Object
      form, that is based on (or derived from) the Work and for which the
      editorial revisions, annotations, elaborations, or other modifications
      represent, as a whole, an original work of authorship. For the purposes
      of this License, Derivative Works shall not include works that remain
      separable from, or merely link (or bind by name) to the interfaces of,
      the Work and Derivative Works thereof.

      "Contribution" shall mean any work of authorship, including
      the original version of the Work and any modifications or additions
      to that Work or Derivative Works thereof, that is intentionally
      submitted to Licensor for inclusion in the Work by the copyright owner
      or by an individual or Legal Entity authorized to submit on behalf of
      the copyright owner. For the purposes of this definition, "submitted"
      means any form of electronic, verbal, or written communication sent
      to the Licensor or its representatives, including but not limited to
      communication on electronic mailing lists, source code control systems,
      and issue tracking systems that are managed by, or on behalf of, the
      Licensor for the purpose of discussing and improving the Work, but
      excluding communication that is conspicuously marked or otherwise
      designated in writing by the copyright owner as "Not a Contribution."

      "Contributor" shall mean Licensor and any individual or Legal Entity
      on behalf of whom a Contribution has been received by Licensor and
      subsequently incorporated within the Work.

   2. Grant of Copyright License. Subject to the terms and conditions of
      this License, each Contributor hereby grants to You a perpetual,
      worldwide, non-exclusive, no-charge, royalty-free, irrevocable
      copyright license to reproduce, prepare Derivative Works of,
      publicly display, publicly perform, sublicense, and distribute the
      Work and such Derivative Works in Source or Object form.

   3. Grant of Patent License. Subject to the terms and conditions of
      this License, each Contributor hereby grants to You a perpetual,
      worldwide, non-exclusive, no-charge, royalty-free, irrevocable
      (except as stated in this section) patent license to make, have made,
      use, offer to sell, sell, import, and otherwise transfer the Work,
      where such license applies only to those patent claims licensable
      by such Contributor that are necessarily infringed by their
      Contribution(s) alone or by combination of their Contribution(s)
      with the Work to which such Contribution(s) was submitted. If You
      institute patent litigation against any entity (including a
      cross-claim or counterclaim in a lawsuit) alleging that the Work
      or a Contribution incorporated within the Work constitutes direct
      or contributory patent infringement, then any patent licenses
      granted to You under this License for that Work shall terminate
      as of the date such litigation is filed.

   4. Redistribution. You may reproduce and distribute copies of the
      Work or Derivative Works thereof in any medium, with or without
      modifications, and in Source or Object form, provided that You
      meet the following conditions:

      (a) You must give any other recipients of the Work or Derivative
          Works a copy of this License; and

      (b) You must cause any modified files to carry prominent notices
          stating that You changed the files; and

      (c) You must retain, in the Source form of any Derivative Works
          that You distribute, all copyright, patent, trademark, and
          attribution notices from the Source form of the Work,
          excluding those notices that do not pertain to any part of
          the Derivative Works; and

      (d) If the Work includes a "NOTICE" text file as part of its
          distribution, then any Derivative Works that You distribute must
          include a readable copy of the attribution notices contained
          within such NOTICE file, excluding those notices that do not
          pertain to any part of the Derivative Works, in at least one
          of the following places: within a NOTICE text file distributed
          as part of the Derivative Works; within the Source form or
          documentation, if provided along with the Derivative Works; or,
          within a display generated by the Derivative Works, if and
          wherever such third-party notices normally appear. The contents
          of the NOTICE file are for informational purposes only and
          do not modify the License. You may add Your own attribution
          notices within Derivative Works that You distribute, alongside
          or as an addendum to the NOTICE text from the Work, provided
          that such additional attribution notices cannot be construed
          as modifying the License.

      You may add Your own copyright statement to Your modifications and
      may provide additional or different license terms and conditions
      for use, reproduction, or distribution of Your modifications, or
      for any such Derivative Works as a whole, provided Your use,
      reproduction, and distribution of the Work otherwise complies with
      the conditions stated in this License.

   5. Submission of Contributions. Unless You explicitly state otherwise,
      any Contribution intentionally submitted for inclusion in the Work
      by You to the Licensor shall be under the terms and conditions of
      this License, without any additional terms or conditions.
      Notwithstanding the above, nothing herein shall supersede or modify
      the terms of any separate license agreement you may have executed
      with Licensor regarding such Contributions.

   6. Trademarks. This License does not grant permission to use the trade
      names, trademarks, service marks, or product names of the Licensor,
      except as required for reasonable and customary use in describing the
      origin of the Work and reproducing the content of the NOTICE file.

   7. Disclaimer of Warranty. Unless required by applicable law or
      agreed to in writing, Licensor provides the Work (and each
      Contributor provides its Contributions) on an "AS IS" BASIS,
      WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or
      implied, including, without limitation, any warranties or conditions
      of TITLE, NON-INFRINGEMENT, MERCHANTABILITY, or FITNESS FOR A
      PARTICULAR PURPOSE. You are solely responsible for determining the
      appropriateness of using or redistributing the Work and assume any
      risks associated with Your exercise of permissions under this License.

   8. Limitation of Liability. In no event and under no legal theory,
      whether in tort (including negligence), contract, or otherwise,
      unless required by applicable law (such as deliberate and grossly
      negligent acts) or agreed to in writing, shall any Contributor be
      liable to You for damages, including any direct, indirect, special,
      incidental, or consequential damages of any character arising as a
      result of this License or out of the use or inability to use the
      Work (including but not limited to damages for loss of goodwill,
      work stoppage, computer failure or malfunction, or any and all
      other commercial damages or losses), even if such Contributor
      has been advised of the possibility of such damages.

   9. Accepting Warranty or Additional Liability. While redistributing
      the Work or Derivative Works thereof, You may choose to offer,
      and charge a fee for, acceptance of support, warranty, indemnity,
      or other liability obligations and/or rights consistent with this
      License. However, in accepting such obligations, You may act only
      on Your own behalf and on Your sole responsibility, not on behalf
      of any other Contributor, and only if You agree to indemnify,
      defend, and hold each Contributor harmless for any liability
      incurred by, or claims asserted against, such Contributor by reason
      of your accepting any such warranty or additional liability.

   END OF TERMS AND CONDITIONS
```
