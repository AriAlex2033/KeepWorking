<p align="center">
  <a name="english"></a><br><br>
  <a href="https://github.com/AriAlex2033/KeepWorking/releases/download/v2.0.0-beta.10/KeepWorking-2.0.0-beta.10.zip"><img src="docs/assets/download-en.svg" alt="Download Keep Working for macOS (ZIP)" width="294"></a>
</p>
<p align="center">
  <a href="#english"><img src="docs/assets/english-active.svg" alt="English" width="106"></a>&nbsp;
  <a href="#zh-cn"><img src="docs/assets/chinese.svg" alt="简体中文" width="106"></a>
</p>
<p align="center">
  <strong>Keep Working</strong> · <a href="https://github.com/AriAlex2033/KeepWorking/releases/tag/v2.0.0-beta.10">2.0.0 Beta 10</a> · Apple silicon · macOS 13 or later<br>
  Signed with Developer ID. This beta is not notarized by Apple.
</p>
<p align="center">
  <a href="https://raw.githubusercontent.com/AriAlex2033/KeepWorking/downloads/v2.0.0-beta.10/KeepWorking-EN.pdf"><img width="680" src="docs/posters/keep-working-en.png" alt="Close your MacBook. Keep it running. Your built-in display can stay on, too. Download the English poster."></a>
</p>
<p align="center">
  <a href="https://raw.githubusercontent.com/AriAlex2033/KeepWorking/downloads/v2.0.0-beta.10/KeepWorking-EN.pdf">English poster (PDF)</a> · <a href="https://raw.githubusercontent.com/AriAlex2033/KeepWorking/downloads/v2.0.0-beta.10/KeepWorking-ZH-CN.pdf">中文海报（PDF）</a> · <a href="https://github.com/AriAlex2033/KeepWorking/releases/download/v2.0.0-beta.10/SHA256SUMS.txt">Checksums</a>
</p>

## Keep your MacBook awake with the lid closed

Keep Working is a free, open-source menu bar app. Start an export or a build, close the lid and let it finish. You can keep the built-in display on separately. Your Mac’s sleep timers stay as you set them.

**New in Beta 10** · Fixed speeds, temperature curves and full speed now apply directly on supported Macs. Only **Test fans** runs a speed test. If the fans are stopped, give them a few seconds to spin up.

### Get started

1. [Download the ZIP](https://github.com/AriAlex2033/KeepWorking/releases/download/v2.0.0-beta.10/KeepWorking-2.0.0-beta.10.zip), unzip it and move **Keep Working** to **Applications**. If an older copy is running, choose **Restore and Quit** in that copy first.
2. Open **Overview** and turn on **Keep Awake**. Approve the background helper when macOS asks. If prompted, allow Keep Working in **System Settings → General → Login Items & Extensions**. The app never saves your password.
3. Turn on **Keep Display On** as well if you want the built-in display to stay active with the lid closed. Both switches start off. Use **Restore and Quit** from the menu bar to restore your previous settings and exit.

| Keep Awake | Keep Display On | What happens |
| :---: | :---: | --- |
| On | Off | Apps can keep working with the lid closed. The display can sleep. |
| On | On | The Mac stays awake and the app tries to keep the built-in display active. |
| Off | On | The display stays on while idle. Closing the lid can still put the Mac to sleep. |
| Off | Off | macOS and other apps manage sleep as usual. |

**Display limits** · With an external monitor connected, the built-in display may briefly go dark when you close the lid. This feature uses private macOS interfaces and may change after a system update. Network tasks still need a working connection.

**Heat and battery** · Use a [stable, well-ventilated surface](https://support.apple.com/en-us/102336). An enclosed backpack can trap heat. If ventilation is limited, pause the task and let your Mac sleep before packing it away. Low battery or severe thermal pressure stops the keep-awake session.

<details>
<summary><strong>Fan control, event history and privacy</strong></summary>

- See temperature and fan speed on supported hardware. Try a curve by adding points and dragging their handles. This beta enables hardware control only on the tested Mac16,5 running build 26B131, with two compatible fans rated for 1,350–5,777 RPM and successful safety checks. Other models use system fan control.
- Lid events, display sleep, system sleep and wake events stay on the Mac for 90 days. Prompt templates are copied manually. The optional red panda is hidden by default.
- The app follows your system language or lets you choose Chinese (Simplified or Traditional), English, Japanese, Korean, German, French, Spanish or Portuguese.

</details>

[Build and test](BUILDING.md) · [MIT license for code](LICENSE) · [Artwork terms](ASSETS.md) · [简体中文 ↓](#zh-cn)

---

<p align="center">
  <a name="zh-cn"></a><br><br>
  <a href="https://github.com/AriAlex2033/KeepWorking/releases/download/v2.0.0-beta.10/KeepWorking-2.0.0-beta.10.zip"><img src="docs/assets/download-zh-CN.svg" alt="下载干活不能停 macOS 版 ZIP" width="294"></a>
</p>
<p align="center">
  <a href="#english"><img src="docs/assets/english.svg" alt="English" width="106"></a>&nbsp;
  <a href="#zh-cn"><img src="docs/assets/chinese-active.svg" alt="简体中文" width="106"></a>
</p>
<p align="center">
  <strong>干活不能停</strong> · <a href="https://github.com/AriAlex2033/KeepWorking/releases/tag/v2.0.0-beta.10">2.0.0 Beta 10</a> · Apple 芯片 Mac · macOS 13 或更高版本<br>
  已使用 Developer ID 签名，尚未经过 Apple 公证。
</p>
<p align="center">
  <a href="https://raw.githubusercontent.com/AriAlex2033/KeepWorking/downloads/v2.0.0-beta.10/KeepWorking-ZH-CN.pdf"><img width="680" src="docs/posters/keep-working-zh-CN.png" alt="MacBook 合盖不休眠，内屏也能常亮。点击下载中文海报。"></a>
</p>
<p align="center">
  <a href="https://raw.githubusercontent.com/AriAlex2033/KeepWorking/downloads/v2.0.0-beta.10/KeepWorking-EN.pdf">English poster (PDF)</a> · <a href="https://raw.githubusercontent.com/AriAlex2033/KeepWorking/downloads/v2.0.0-beta.10/KeepWorking-ZH-CN.pdf">中文海报（PDF）</a> · <a href="https://github.com/AriAlex2033/KeepWorking/releases/download/v2.0.0-beta.10/SHA256SUMS.txt">校验值</a>
</p>

## 合上 MacBook，手里的任务接着跑

干活不能停是一款免费开源的 Mac 菜单栏应用。导出视频、编译代码时，合上电脑也能让任务继续。内屏是否常亮由你决定，原来的系统休眠计时不会被改写。

**Beta 10 更新**　支持调速的 Mac 现在可以直接应用固定转速、温控曲线或满速，运行中不再自动重测。只有手动点「测试调速」才会开始测试。风扇从 0 转启动时，请稍等几秒。

### 开始使用

1. [下载安装包](https://github.com/AriAlex2033/KeepWorking/releases/download/v2.0.0-beta.10/KeepWorking-2.0.0-beta.10.zip)，解压后将 **干活不能停** 拖入「应用程序」。如果旧版仍在运行，请先在旧版中选择「恢复并退出」。
2. 在「总览」打开 **永不休眠**，首次使用按提示授权后台辅助程序。如果系统要求，请在「系统设置 → 通用 → 登录项与扩展」里允许「干活不能停」在后台运行。应用不会保存管理员密码。
3. 希望合盖后内屏也亮着，再打开 **保持屏幕常亮**。两项默认都关闭。需要完全退出时，请从菜单栏选择「恢复并退出」。

| 永不休眠 | 保持屏幕常亮 | 实际效果 |
| :---: | :---: | --- |
| 开 | 关 | 合盖后任务继续，屏幕可以熄灭。 |
| 开 | 开 | 保持电脑运行，同时尝试让合盖后的内屏继续亮着。 |
| 关 | 开 | 防止屏幕因闲置熄灭，合盖仍可能休眠。 |
| 关 | 关 | 由 macOS 和其他应用管理休眠。 |

**显示限制**　接外屏时，合盖瞬间内屏可能短暂变黑再亮起。合盖亮屏依赖 macOS 非公开接口，系统更新可能影响效果。联网任务仍需稳定的网络。

**散热与电量**　合盖运行时请[保持通风](https://support.apple.com/zh-cn/102336)。放入密闭背包可能导致过热。若无法保持通风，请先暂停任务，让 Mac 休眠后再装包。电量过低或系统热压力严重时，防休眠会自动停止。

<details>
<summary><strong>风扇调速、运行记录和隐私</strong></summary>

- 在支持的机型上查看温度和风扇转速，添加节点并用拉杆调整温控曲线。此测试版仅在通过安全检查的 Mac16,5、系统构建 26B131、双风扇转速范围均为 1,350–5,777 RPM 的组合上开放实机调速，其他机型由系统自动调速。
- 合盖、屏幕熄灭、系统休眠和唤醒记录仅在本机保留 90 天。提示词由你手动复制。小熊猫彩蛋默认隐藏。
- 支持跟随系统语言，也可手动选择中文（简体或繁体）、英语、日语、韩语、德语、法语、西班牙语和葡萄牙语。

</details>

[详细使用说明](使用说明.txt) · [构建与测试](BUILDING.md#中文) · [代码许可](LICENSE) · [美术资源说明](ASSETS.md) · [English ↑](#english)
