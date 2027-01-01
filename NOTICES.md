# Notices

Agent Triforge is MIT licensed ([LICENSE](LICENSE)). It contains code from the project below.

## Compound Engineering

- Source: <https://github.com/EveryInc/compound-engineering-plugin>, commit `195be44f321edb746afe28c95407f4f1748d2c59`, MIT license.
- `scripts/lib/acp-peer.sh`: the part between the two `acpx transport` comment lines is a byte-for-byte copy from `skills/ce-code-review/scripts/cross-model-adversarial-review.sh`. The functions after it that share a name with one in that part are Triforge's changed versions, and `peer_alive`, `reap` and the run loop follow the same file.
- `scripts/fixtures/acp-stub-agent.mjs`: a byte-for-byte copy of `tests/fixtures/acp-stub-agent.mjs`.
- `scripts/acpx-contract.sh` and `.github/workflows/acpx-canary.yml`: shell versions of the cases in `tests/acpx-contract.test.ts` and of the weekly check in `.github/workflows/acpx-canary.yml`.

```text
MIT License

Copyright (c) 2025 Every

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
