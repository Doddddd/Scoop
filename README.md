# Scoop CLI 选项变更说明

上游原始文档已迁移至 [readme.upstream.md](./readme.upstream.md)。本文说明相对上游 Scoop 的命令变更及相关行为差异。

**范围和目标**：`update` 和 `cleanup` 默认处理当前用户安装的软件，`-g` / `--global` 则只处理全局安装的软件（需要管理员权限）。范围选项不改变仓库和共享缓存的范围。指定软件时只写已安装的名称，如 `git`，不加仓库前缀、路径或版本号。名称不区分大小写，重复名称只处理一次。指定的软件在所选范围内未安装时，命令在处理任何软件之前报错。

## 1. `scoop update`

### 新命令与选项

```powershell
scoop update [options]                    # 更新所有仓库与已安装软件
scoop update bucket [<bucket>...] [--force] # 更新所有仓库，或仅更新指定仓库
scoop update scoop [--force]              # 仅更新 Scoop 自身，不等待自动更新周期
scoop update app [<app>...] [options]     # 更新所有已安装软件，或仅更新指定软件
```

对于 `bucket` 和 `scoop`，`-f` / `--force` 会在成功拉取远端分支后重置本地分支，丢弃该分支上仅存在于本地的提交、已暂存及未暂存的修改，并删除未跟踪文件。仓库强制更新不会强制更新 Scoop 自身。

软件更新选项：

- `-f`, `--force`：即使没有新版本也强制重新更新
- `-g`, `--global`：更新全局安装的软件
- `-i`, `--independent`：不自动安装依赖
- `-k`, `--no-cache`：忽略已有缓存，重新下载一次；安装时使用本次下载的文件
- `-s`, `--skip-hash-check`：跳过哈希校验
- `-q`, `--quiet`：隐藏额外提示信息

新增配置项：

- `scoop_auto_update`（`$true` | `$false`，默认 `$false`）：
  - 设为 `true` 时，执行任何 `scoop update` 命令都会先更新 Scoop 自身；
  - 设为 `false` 或未设置时，仅在执行不带子命令的 `scoop update` 且距离上次自身更新满 7 天时自动更新 Scoop；没有有效记录时视为已到期。`scoop update scoop` 不受此配置影响。
  - `scoop hold scoop` 仍可暂停自身更新。跳过或更新失败不会推进自身更新时间。
  - 未启用 `autostash_on_conflict` 时，若本地修改导致自身更新中止，显式执行的 `scoop update scoop` 返回退出码 `1`；自动自身更新中止不影响后续的仓库或软件更新。

### 已移除与替代关系

| **旧用法 / 旧选项** | **新用法** | 说明 |
| --- | --- | --- |
| `scoop update` | `scoop update bucket` | 仅更新仓库；此子命令只在启用 `scoop_auto_update` 时刷新 Scoop 自身 |
| `scoop update *` / `-a` / `--all` | `scoop update` 或 `scoop update app` | `scoop update` 更新全部仓库与软件，`scoop update app` 仅更新全部软件 |
| `scoop update <app>...` | `scoop update app <app>...` | 更新指定软件需显式使用 `app` 子命令 |
| 通配符 `*` | / | 已移除通配符匹配；不传名称默认更新全部仓库或软件，传名称只更新列出的目标 |

## 2. `scoop cleanup`

### 新命令与选项

```powershell
scoop cleanup [options]                   # 清理所有已安装软件的旧版本并清理缓存
scoop cleanup app [<app>...] [options]    # 清理所有已安装软件，或仅清理指定软件的旧版本
scoop cleanup cache                       # 清理下载缓存与临时/无效文件
```

可用选项（仅适用于清理软件）：

- `-g`, `--global`：清理全局安装的软件

`scoop cleanup cache` 行为：

- 已安装软件（含用户范围与全局范围）：只保留当前启用版本的缓存，清理其余版本缓存；
- 未安装软件：只保留最新版本的缓存，清理其余旧版本缓存；
- 同时清理 `.download`、`.aria2`、`.aria2__temp` 和对应的未完成 aria2 下载及无效缓存文件。未安装的 nightly 版本按日期比较。
- 有效缓存文件名为 `应用名#版本#7位十六进制摘要[.扩展名]`。**旧式 URL 文件名不再复用，清理时会被删除。**

清理软件时会保留当前版本、持久化数据及无法确认为旧版本的用户目录；无法确定当前版本时跳过该软件。强制重装留下的旧版本备份也在清理范围内。

### 已移除与替代关系

| **旧用法 / 旧选项** | **新用法** | 说明 |
| --- | --- | --- |
| `scoop cleanup * -k` / `scoop cleanup -a -k` | `scoop cleanup` | 无参数时同时清理全部已安装软件的旧版本与下载缓存 |
| `-k` / `--cache` | `scoop cleanup cache` | 缓存清理是独立子命令，不接受软件名或 `-g` |
| `scoop cleanup *` / `-a` / `--all` | `scoop cleanup app` | 仅清理全部已安装软件的旧版本 |
| `scoop cleanup <app>...` | `scoop cleanup app <app>...` | 清理指定软件需显式使用 `app` 子命令 |
| 通配符 `*` | 省略名称参数 | 已移除通配符匹配；不传名称默认清理全部已安装软件，传名称只清理列出的目标 |

## 3. 其他行为变更

- **自动刷新**：`install`、`download`、`virustotal` 在仓库距上次刷新满 3 小时或没有有效记录时仅刷新仓库，不更新 Scoop 或已安装软件。`-u` / `--no-update-scoop` 跳过此次刷新。隐式刷新失败时警告并使用本地清单。
- **配置与日志**：`last_update` 记录全量仓库刷新成功的时间，指定仓库更新不改变它；`last_scoop_update` 独立记录自身更新时间。`export --config` 不导出这两个时间。`show_update_log` 默认改为 `false`，设为 `true` 可显示提交记录。未配置 `scoop_repo` 或 `scoop_branch` 时直接使用默认值，不再写入配置文件。
- **仓库**：Git 拉取失败时返回非零状态，不继续执行本次全量更新的软件阶段。将非 Git 的 `main` 仓库转换为 Git 仓库前，在 `workspace` 下保留原目录的备份。启用 SQLite 缓存时，仓库中删除、重命名的清单也会同步到本地索引。
- **软件更新**：不再先执行旧版的卸载钩子和卸载程序。更新使用同一份清单解析依赖、下载并安装，先运行新版安装程序，再切换当前版本。旧版目录保留到清理时；同版本强制重装在切换前的准备阶段失败时会尝试恢复原目录。清单缺失或架构不支持时不再报告为已是最新版本。
- **下载与依赖**：更新时先下载或读取缓存，默认校验一次安装包哈希，再检查软件是否正在运行。若正在运行，则保留缓存并报告该软件更新失败，关闭软件后重试可复用缓存。安装时不重复校验。nightly 本身免校验，不影响依赖的校验。依赖解析按仓库或 URL 区分同名清单并检测循环依赖。
- **版本与切换**：清单版本不能以点结尾，也不能命名为 `current`。启用目录链接时，以 `current` 实际指向的目录确定当前版本；禁用链接时，版本识别以 `scoop-install.json` 的时间为准，`reset` 会刷新所选版本的记录。软件自带的 `install.json` 不再作为版本识别依据。
- **清单维护脚本**：`bin/auto-pr.ps1` 在发布前检查 `checkver.ps1` 的完成状态及变更清单。检查失败时可仅重试失败项；不重试则停止发布，`-ThrowError` 模式直接抛错。
