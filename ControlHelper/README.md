# 共用后台辅助程序

默认用 `bash build.sh` 构建本地签名版。如果有多个开发者证书，可通过环境变量 `KW_SIGN_IDENTITY` 指定 Developer ID Application 签名身份。脚本只在本机完成签名和打包，不上传或公证。不要把证书、密码或密钥写进仓库。开发用的旧版兼容构建单独输出到 .build/legacy-only。

主应用位于 /Applications。首次使用永不休眠或调速时，或用户在设置页点击首次授权时，调用一次 SMAppService 注册。授权属于 macOS，应用不会保存管理员密码、授权令牌或替用户更改系统开关。收到 requiresApproval 后，须在系统设置的「登录项」中允许「干活不能停」。登录启动与后台许可是两个独立设置。关闭后台许可不触发自动重新注册。

## 连接和恢复

主程序与辅助程序通过 Developer ID 证书类型、团队及标识符双向验证。后台程序只接受当前控制台用户的连接。接口只接受预定义操作和有大小限制的风扇配置，不接受任意命令、硬件键或路径。

两项功能分别持有连接，系统电源与风扇控制彼此独立。电源会话保存原有禁睡状态。调速先验证风扇响应，继续使用机型和系统构建范围检查、热压力保护和恢复核验。停止控制后要检查恢复记录和读回值。启动时只恢复中断的状态，用户未启用自动功能时不主动接管。移除辅助程序前须关闭常驻、交还风扇且无待恢复记录。

## 本机检查

```sh
bash test.sh
bash Tests/Shared/verify-package.sh "/Applications/干活不能停.app"
"/Applications/干活不能停.app/Contents/MacOS/LidStay" --diagnose
```

`--diagnose` 只读检查本机。已批准后，`--probe-control` 可以验证已签名连接。它不请求授权或启用任何新会话。已中断的历史会话可能由启动的服务自动恢复。

`--verify-shared` 是会临时改变禁睡和双风扇状态的实机检查。只适用于已获授权、接通电源、开盖、通风、系统自动散热且应用已正常退出的设备。它不修改用户偏好，不接收目标转速或命令参数。应核对实测结果及退出后恢复情况，不要通过模拟结果推断实机验证成功。

参考 [Apple 对后台辅助程序的说明](https://developer.apple.com/documentation/servicemanagement/updating-helper-executables-from-earlier-versions-of-macos) 和 [macOS 后台 App 活动](https://support.apple.com/zh-cn/125671)。
