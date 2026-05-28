# Remove-EasyConnect

`Remove-EasyConnect.ps1` 是一个用于清理深信服 EasyConnect / Sangfor SSL VPN 残留的 PowerShell 脚本。

它适合在 EasyConnect 正常卸载不干净、残留服务/驱动/进程/目录/快捷方式，或者 Windows 弹出 LSA Protection 拦截 Sangfor 组件时使用。

脚本默认是预览模式，不加 `-Apply` 不会执行任何删除操作。

---

## 功能说明

脚本会尝试清理以下内容：

- EasyConnect / Sangfor 相关进程
- EasyConnect / Sangfor 相关 Windows 服务
- Sangfor 虚拟网卡、TCP、DNS 相关驱动服务
- Sangfor 驱动包
- 常见安装目录和用户目录残留
- 注册表残留项
- Services 注册表残留项
- 桌面快捷方式
- 开始菜单快捷方式
- 任务栏/开始菜单固定快捷方式
- 被占用文件的“重启后删除”登记
- 开机后自动补扫任务

清理完成后，开机补扫任务会自动删除自己。

---

## 适用场景

适用于以下情况：

- EasyConnect 卸载后仍然有 Sangfor 目录残留
- Windows 安全中心提示拦截 `SangforNspX64.dll`
- 系统服务中仍有 Sangfor 服务
- 系统驱动中仍有 Sangfor 驱动
- 桌面或开始菜单仍有 EasyConnect 快捷方式
- `C:\Program Files (x86)\Sangfor` 无法手动删除
- `SangforVnic`、`SangforTcpDrv`、`SangforDnsDrv` 等驱动无法立即释放

---

## 文件结构建议

建议目录结构如下：

```text
easyconnect-cleaner/
├─ Remove-EasyConnect.ps1
└─ README.md
```

---

## 使用前准备

请以管理员身份打开 PowerShell。

进入脚本目录：

```powershell
cd path\to\easyconnect-cleaner
```

解除脚本锁定，并临时允许当前 PowerShell 窗口运行脚本：

```powershell
Unblock-File .\Remove-EasyConnect.ps1
Set-ExecutionPolicy -Scope Process Bypass -Force
```

说明：

- `Unblock-File` 用于解除从网络下载脚本后的安全锁定。
- `Set-ExecutionPolicy -Scope Process Bypass -Force` 只对当前 PowerShell 窗口有效，不会永久修改系统策略。

---

## 预览模式

正式删除前，建议先运行预览：

```powershell
.\Remove-EasyConnect.ps1
```

预览模式下会显示将要处理的内容，但不会真的停止进程、删除服务或删除文件。

如果输出中出现类似内容，说明识别正常：

```text
SangforPW
SangforSP
SangforTcpDrv
SangforDnsDrv
SangforVnic
ECAgent.exe
C:\Program Files (x86)\Sangfor
```

---

## 正式清理

推荐使用以下命令：

```powershell
.\Remove-EasyConnect.ps1 -Apply -DeepDriverClean -ScheduleDeleteOnReboot -PostRebootFinalPass
```

参数说明：

| 参数 | 作用 |
|---|---|
| `-Apply` | 执行真实清理。不加这个参数时只预览。 |
| `-DeepDriverClean` | 清理 Sangfor 驱动包和系统驱动残留。 |
| `-ScheduleDeleteOnReboot` | 将当前被占用或无法立即删除的文件登记为重启后删除。 |
| `-PostRebootFinalPass` | 注册一个开机后自动补扫任务，用于重启后再次清理残留。 |

这个命令不会自动重启电脑。

---

## 重启

正式清理完成后，建议手动重启：

```powershell
shutdown /r /t 0
```

EasyConnect 会安装网络相关内核驱动。即使脚本已经停止服务、删除服务、删除驱动服务、卸载驱动包，部分驱动仍可能需要通过重启让 Windows 完成释放。

---

## 重启后验证

重启后等待 30 秒左右，检查开机补扫任务是否已经自删：

```powershell
Get-ScheduledTask -TaskName EasyConnectCleanupFinalPass -ErrorAction SilentlyContinue
```

如果没有任何输出，说明补扫任务已经运行并删除自己。

然后再次运行预览：

```powershell
cd path\to\easyconnect-cleaner
Set-ExecutionPolicy -Scope Process Bypass -Force
.\Remove-EasyConnect.ps1
```

理想输出中，这几部分应为空：

```text
Remaining processes:

Remaining services:

Remaining system drivers:
```

目录检查应显示：

```text
Not found: C:\Program Files\Sangfor
Not found: C:\Program Files (x86)\Sangfor
Not found: C:\ProgramData\Sangfor
Not found: C:\Users\<用户名>\AppData\Roaming\Sangfor
Not found: C:\Users\<用户名>\AppData\Local\Sangfor
Not found: C:\Users\<用户名>\AppData\Local\Temp\Sangfor
Not found: C:\Users\Public\Sangfor
```

---

## 快捷方式清理

脚本会扫描并删除 EasyConnect / Sangfor 相关 `.lnk` 快捷方式，包括：

```text
C:\Users\<用户名>\Desktop
C:\Users\Public\Desktop
C:\Users\<用户名>\AppData\Roaming\Microsoft\Windows\Start Menu\Programs
C:\ProgramData\Microsoft\Windows\Start Menu\Programs
C:\Users\<用户名>\AppData\Roaming\Microsoft\Internet Explorer\Quick Launch
C:\Users\<用户名>\AppData\Roaming\Microsoft\Internet Explorer\Quick Launch\User Pinned\TaskBar
C:\Users\<用户名>\AppData\Roaming\Microsoft\Internet Explorer\Quick Launch\User Pinned\StartMenu
```

判断依据包括：

- 快捷方式文件名包含 `Sangfor`、`EasyConnect`、`aTrust`
- 快捷方式目标路径包含 `Sangfor`、`EasyConnect`、`aTrust`
- 快捷方式工作目录包含 `Sangfor`、`EasyConnect`、`aTrust`

---

## 可选：网络重置

默认不建议加 `-ResetNetwork`。

只有在清理后出现网络异常时，再使用网络重置。

带网络重置的完整清理命令：

```powershell
.\Remove-EasyConnect.ps1 -Apply -DeepDriverClean -ScheduleDeleteOnReboot -PostRebootFinalPass -ResetNetwork
```

也可以单独执行：

```powershell
netsh winsock reset
netsh int ip reset
ipconfig /flushdns
```

执行后需要重启电脑。

---

## 关于 Delete-on-reboot 汇总

清理过程中可能出现类似汇总：

```text
Delete-on-reboot schedule summary:
  Scheduled successfully: 0
  Failed to schedule:      580
```

如果最终检查中目录已经显示 `Not found`，这通常不是失败。

原因是部分文件已经被前面的删除逻辑直接删掉，后续再登记“重启后删除”时路径已经不存在，所以统计为失败。

判断是否清理成功，应以后面的最终检查为准：

- `Remaining processes` 为空
- `Remaining services` 为空
- `Remaining system drivers` 为空
- 常见目录均为 `Not found`
- 开机补扫任务不存在

---

## 常见问题

### 为什么需要重启？

EasyConnect 会安装网络相关内核驱动。驱动加载后可能被 Windows 内核、网络协议栈或 System 进程持有。

脚本可以停止服务、删除驱动服务、卸载驱动包，但已经加载的驱动有时必须重启后才能完全释放。

### 开机补扫任务会自己删除吗？

会。

使用 `-PostRebootFinalPass` 时，脚本会注册一个名为：

```text
EasyConnectCleanupFinalPass
```

的计划任务。

该任务会在开机后以 SYSTEM 权限运行一次补扫。补扫执行结束后，脚本会删除这个任务，并尝试删除临时脚本目录：

```text
C:\ProgramData\EasyConnectCleanup
```

### 为什么脚本主体尽量不用中文？

PowerShell 可以使用中文，但 Windows PowerShell 5.1 对脚本文件编码比较敏感。

为了避免中文乱码、复制粘贴导致语法异常、不同系统编码不一致等问题，脚本主体尽量使用英文 ASCII，更适合跨机器运行和排错。

### 运行脚本提示未签名怎么办？

执行：

```powershell
Unblock-File .\Remove-EasyConnect.ps1
Set-ExecutionPolicy -Scope Process Bypass -Force
```

然后重新运行脚本。

### 如果还有残留目录怎么办？

先重启，再运行预览：

```powershell
.\Remove-EasyConnect.ps1
```

如果预览仍有残留，再执行：

```powershell
.\Remove-EasyConnect.ps1 -Apply -DeepDriverClean -ScheduleDeleteOnReboot -PostRebootFinalPass
```

如果仍然无法删除，可以进入 Windows 安全模式后运行同样命令。

---

## 推荐完整流程

```powershell
cd path\to\easyconnect-cleaner
Unblock-File .\Remove-EasyConnect.ps1
Set-ExecutionPolicy -Scope Process Bypass -Force

# 1. 预览
.\Remove-EasyConnect.ps1

# 2. 正式清理
.\Remove-EasyConnect.ps1 -Apply -DeepDriverClean -ScheduleDeleteOnReboot -PostRebootFinalPass

# 3. 手动重启
shutdown /r /t 0

# 4. 重启后验证任务是否自删
Get-ScheduledTask -TaskName EasyConnectCleanupFinalPass -ErrorAction SilentlyContinue

# 5. 最终预览检查
cd path\to\easyconnect-cleaner
Set-ExecutionPolicy -Scope Process Bypass -Force
.\Remove-EasyConnect.ps1
```

---

## 清理成功标准

满足以下条件即可认为 EasyConnect 已清理完成：

```text
Remaining processes: 为空
Remaining services: 为空
Remaining system drivers: 为空
EasyConnectCleanupFinalPass 任务不存在
C:\Program Files (x86)\Sangfor 不存在
C:\ProgramData\Sangfor 不存在
C:\Users\<用户名>\AppData\Roaming\Sangfor 不存在
C:\Users\Public\Sangfor 不存在
桌面 EasyConnect 快捷方式不存在
开始菜单 EasyConnect 快捷方式不存在
```

---

## 注意事项

- 请以管理员身份运行 PowerShell。
- 建议先运行预览模式。
- 不建议在 EasyConnect 安装器仍在运行时执行正式清理。
- 不建议默认使用 `-ResetNetwork`，除非网络异常。
- 驱动清理后建议重启。
- 如果是在生产环境或重要电脑上操作，建议先创建系统还原点。
