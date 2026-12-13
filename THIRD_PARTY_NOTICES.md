# Third-party notices

This project uses the following third-party software.

| Name | Version | License | How it is used |
|---|---|---|---|
| bleak | 0.22.3 (the version tested here) | MIT | Python dependency, installed by pip. Bluetooth Low Energy. |

pip also installs these packages, each with its own license file: on Python 3.11, typing-extensions (PSF-2.0), needed by bleak; on macOS, pyobjc-core, pyobjc-framework-CoreBluetooth, pyobjc-framework-libdispatch and the pyobjc frameworks they need (MIT), for bleak's CoreBluetooth backend; on Linux, dbus-fast (MIT). None of them is copied into this repository.

## bleak 0.22.3

Copyright (c) 2020, Henrik Blidh

bleak is not copied into this repository. pip installs it together with its own `LICENSE` file, quoted here as shipped.

```
MIT License

Copyright (c) 2020, Henrik Blidh

Permission is hereby granted, free of charge, to any person obtaining a copy of this software and associated documentation files (the "Software"), to deal in the Software without restriction, including without limitation the rights to use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of the Software, and to permit persons to whom the Software is furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.
```
