# Build and test

Use an Apple silicon Mac, Xcode with the macOS 26 SDK or later, the command-line tools and Python 3. No external packages are required. The minimum deployment target is macOS 13.

### Local build

```sh
KW_SHARED_CONTROL=0 KW_SIGN_IDENTITY=- bash build.sh
bash test.sh
```

The app lands in `.build/legacy-only/`. This development build uses ad hoc signing. It does not include the shared Developer ID helper, so hardware controls can require one-off administrator approval. The test suite uses simulated power and fan operations. Return the fans to system control before running tests in a local terminal that allows Unix domain sockets.

### Signed build

```sh
bash build.sh
bash Tests/Shared/verify-package.sh "dist/干活不能停.app"
```

Set `KW_SIGN_IDENTITY` to your own Developer ID Application identity if you have multiple signing identities. The script signs and packages locally. It does not notarize or upload the result. The prebuilt Beta 10 uses the signed helper. See the [helper notes in Chinese](ControlHelper/README.md).

### Preview and check idle behavior

```sh
bash Tests/Preview/run.sh --panda
bash Tests/Preview/run.sh --dashboard
bash Tests/Preview/run.sh --navigation
```

These previews use separate preferences in a logged-in graphical session. To observe a five-minute idle timer, confirm that the active power source actually has a five-minute timer, enable only **Keep Awake** and leave the Mac untouched for the entire observation.

```sh
mkdir -p .build
python3 -B Tests/Power/observe_idle.py --seconds 380 > .build/idle.jsonl
python3 -B Tests/Power/summarize_idle.py .build/idle.jsonl
```

The observer makes no settings changes and does not simulate input. Check the timer, idle duration, sample gaps, other active assertions and sleep history before interpreting the results. Keep personal logs out of the repository.

## 中文



在 Apple 芯片 Mac 上安装包含 macOS 26 或更新 SDK 的 Xcode 和命令行工具。使用与工具链配套的 Python 3。无需拉取第三方包。

```sh
# 无开发者证书的本地开发构建。输出在 .build/legacy-only
KW_SHARED_CONTROL=0 KW_SIGN_IDENTITY=- bash build.sh

# 自动化测试。模拟电源写入与风扇硬件，不要求管理员权限
bash test.sh

# 这些预览使用独立配置，在登录的图形会话运行
bash Tests/Preview/run.sh --panda
bash Tests/Preview/run.sh --dashboard
bash Tests/Preview/run.sh --navigation
```

开发构建不具备签名版的共享授权，启用硬件功能可能单次请求管理员验证。运行测试前请先把风扇交还系统，以免正在使用的调速记录影响模拟测试。若只看界面，运行预览即可。

```sh
# 使用本机 Developer ID Application 证书构建带共享后台服务的版本
KW_SHARED_CONTROL=1 bash build.sh
bash Tests/Shared/verify-package.sh "dist/干活不能停.app"
```

多份签名身份时可设置 KW_SIGN_IDENTITY。构建脚本不上传文件，也不执行 Apple 公证。当前 Beta 包尚未公证。辅助程序校验和手动实机测试要求见[后台服务说明](ControlHelper/README.md)。

## 验证闲置休眠

运行已安装的版本，确认电源设置中的实际计时，仅打开“永不休眠”。在空闲计时为 5 分钟时，可运行下面的只读检查，并静置电脑至少 6 分钟。

```sh
mkdir -p .build
python3 -B Tests/Power/observe_idle.py --seconds 380 > .build/idle.jsonl
python3 -B Tests/Power/summarize_idle.py .build/idle.jsonl
```

只读检查不会改动任何系统设置或模拟键鼠输入。报告区分实际空闲、经过时间、系统禁睡标志、当前电源计时和进程持有的请求。若计时为 0、期间有操作或采样中断，不能仅凭电脑仍在运行认定通过了指定计时。检查其他程序的请求和系统休眠记录，再关闭开关核对原值。不要把个人运行日志提交到仓库。
