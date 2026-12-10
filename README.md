# Netease::MusicBox

用 Raku 编写的网易云音乐终端播放器。

## 界面预览

**主菜单**：未播放时隐藏顶部和底部状态栏。

![MusicBox 主菜单，显示排行榜、搜索及个人歌单等入口](docs/screenshots/menu.png)

**排行榜**：箭头和青绿色高亮标识当前选项。

![MusicBox 排行榜，热歌榜处于选中状态](docs/screenshots/charts.png)

**歌曲播放**：展示音质、歌曲信息、进度、歌词及对齐的歌曲列表，箭头跟随当前歌曲。

![MusicBox 播放界面，包含无损音质、进度条、歌词和歌曲列表](docs/screenshots/playback.png)

## 启动

```sh
zef install Netease::MusicBox
musicbox
```

需要真实终端和 UTF-8 环境。无参数进入交互界面；`?` 查看快捷键。`q` 会停止正在播放的音乐并退出，同时关闭后台进程；CLI 也可用 `musicbox daemon stop` 完全停止。

```sh
musicbox search '晴天' --limit 5
musicbox toplist
musicbox playlist show 3779629 --json
musicbox play --id 33894312
musicbox status --json
musicbox pause
musicbox resume
musicbox volume +5
musicbox mode ordered-loop
musicbox queue list
musicbox queue move 0 2
musicbox queue remove 2
musicbox queue shuffle
musicbox timer 30
musicbox timer 0
musicbox lyrics --current --json
musicbox daemon stop
```

`--index` 和 `queue play INDEX` 使用从 0 开始的索引。歌曲、歌单、专辑等 ID 使用网易云服务端 ID。音质与可播放范围取决于服务返回的数据和登录账号权限。

## 登录

交互界面的“扫码登录”会显示二维码并轮询结果，需要在网易云音乐 App 扫描并确认。建议窗口至少 60 列、26 行。终端较小时可使用 CLI 输出二维码。

CLI 分两步，不会要求账号密码：

```sh
musicbox auth login --no-wait
# 使用返回的 unikey 检查扫码结果：
musicbox auth login --check UNIKEY --json
musicbox auth status --json
musicbox auth logout --yes
```

`--no-wait` 会同时打印二维码、`UNIKEY` 和带有该 key 的检查命令，然后退出。手机授权后，必须执行打印的 `--check` 命令，客户端才会获取登录结果并保存会话。`--check` 返回 `waiting_scan`、`waiting_confirm`、`success`、`expired` 等状态。命令之间保持同一个 deviceId 和 Cookie 文件。每日推荐、云盘、私人 FM 等需要登录。二维码生成与模拟登录状态已测试，用户已反馈真实扫码登录成功。

## 交互界面

| 按键 | 操作 |
| --- | --- |
| j / k、方向键 | 移动；数字前缀重复移动 |
| Enter / l、h | 进入或播放、返回 |
| u / d、g / G | 翻页、首尾；数字 + G 跳转 |
| Space、[ / ] | 暂停 / 恢复、上一首 / 下一首 |
| = / -、P | 音量、切换播放模式 |
| f、m、p、i | 当前列表模糊过滤、主菜单、队列、歌词 |
| s / c / r | 本地收藏、收藏列表、删除条目（队列中会保存） |
| o / z / S | 歌曲热评与最新评论、电台列表、随机排序 |
| R | 在歌单列表中强制重新读取所选歌单 |
| a、A、J / K | 加入队列、进入专辑、调整顺序（播放队列会保存） |
| ,、.、/ | 红心歌曲、丢弃 FM 歌曲、获取下一批 FM |
| C、t、w、q | 缓存所选歌曲、定时停止退出、确认登出、停止播放并退出 |

搜索支持 `artist:`、`album:`、`playlist:`、`dj:` 前缀。按 `f` 在当前列表内模糊匹配歌名、歌手和专辑，支持 Unicode 大小写折叠、错字及相邻字母颠倒；完整匹配优先，其次按相关度显示最多 100 项。匹配在后台运行，继续输入会取消过期查询。按 Enter 结束输入，再按 Enter 播放选中项；队列过滤后的条目仍对应原队列索引，不会替换整个队列。

播放队列中的 `r` 删除对应位置，`S` 随机排序，`J/K` 调整顺序；更改其他项时保持当前播放歌曲。过滤后用 `r` 仍按原位置删除；调整顺序需先按 `f`、Enter 清除过滤再排序。其他歌曲列表的排序和删除只影响浏览结果。艺术家入口提供热门歌曲与专辑；电台节目会逐页读取全部结果。按 `o` 查看所选歌曲的热评与最新评论。

进入过的歌单内容在当前界面实例中缓存 60 秒，最多保留 5 个歌单；短时间返回再进入时复用已读取内容，减少重复请求。超过时限、切换音质或在歌单列表按 `R` 时重新读取，登录 / 登出会清除缓存。缓存只用于浏览；播放仍按歌曲 ID 交给后台获取链接。

私人 FM 播完一批后会异步追加下一批，暂停之外的停止操作或更换队列会取消待处理的补歌结果。`.` 反馈并跳过实际当前播放的 FM 歌曲。失败时可查看 `status --json` 的 `background_error`，按下一曲重试。

`t` 设置定时停止，输入 `0` 取消；`timer MINUTES` 提供同样的 CLI 控制。定时任务由 daemon 执行；按 `q` 退出时会停止音乐、关闭 daemon 并取消定时任务。

播放时后台读取 LRC 歌词和翻译，状态栏显示当前行；`i` 打开歌词列表并按播放时间自动定位。mpv 支持跳转后同步歌词，mpg123 使用后端报告的播放时间。无歌词或请求失败不会阻止播放。`lyrics --current --json` 返回 `timeline`、`current`、`loaded`；首次请求可能仍在加载，可稍后再查。

## 配置和数据

默认写入 `~/.netease-musicbox-raku`。设置 `XDG_CONFIG_HOME` 时使用其下的 `netease-musicbox-raku`，`MUSICBOX_HOME` 优先级最高。不会自动读取或覆盖 Python 版的数据。

- `config.json`：配置，可直接编辑；支持 Python 的 `{ "value": ... }` 包装格式。
- `database.json`：队列、收藏、歌曲信息、音量及播放模式。
- `cookie.txt`：Netscape Cookie 文件，保存扫码会话。
- `musicbox.log`：后台进程输出。
- `cached/`：手动或自动缓存的音频，按歌曲 ID、音质和格式区分；后续播放优先使用已有缓存。

目录权限 0700，数据库和 Cookie 文件权限 0600。数据库和 Cookie 的更新使用线程锁、文件锁和原子替换。

```sh
musicbox config list
musicbox config get player_backend
```

常用配置示例见 `examples/config.json`。默认 MP3 用 mpg123，无损 / HiRes 自动选择 mpv；设 `player_backend` 为 `mpv` 可统一使用 mpv。`seek` 仅支持正在运行的 mpv。修改配置后运行 `musicbox daemon restart`，这会停止当前播放。

| 配置 | 默认值 | 行为 |
| --- | --- | --- |
| `cache` | `false` | 播放时自动缓存完整歌曲；试听片段不自动缓存 |
| `show_lyrics` | `true` | 播放时后台读取歌词；按 `i` 仍可主动获取 |
| `translation` | `true` | 在歌词时间轴及界面显示翻译 |
| `page_length` | `0` | 每页条数，0 默认最多 10 项并随终端高度缩减 |
| `mouse_movement` | `false` | 启用终端鼠标滚轮与点击选择 |
| `notifier` | `false` | 切歌时发送桌面通知，macOS 使用 osascript，Linux 需 notify-send |
| `osdlyrics` | `false` | 用 mpv 打开独立的浮动歌词窗口，需图形桌面及 mpv |
| `osdlyrics_font_size` | `32` | 桌面歌词字号 |
| `osdlyrics_geometry` | `900x130+50%+90%` | mpv 窗口尺寸及位置 |
| `osdlyrics_on_top` | `true` | 歌词窗口置顶 |
| `proxy` | `""` | 读取代理环境变量；设为 `"direct"` 强制直连，或填入代理 URL |
| `global_hotkeys` | `false` | macOS 后台全局快捷键开关 |

旧 `keymap` 可以只定义部分操作，其余使用默认值。兼容旧 `colors` 的 256 色 `pair1`–`pair5` 色对、`curses_transparency` 和左右留白比例；默认跟随终端主题，二维码使用固定黑白色。`playing_volume` 用作新数据库的初始音量，已有数据库的音量优先。

缓存下载在后台进行，同时只运行一个下载任务。下载完成后记录到数据库，当前播放保持原链接；下次播放使用缓存。已有任务时手动按 `C` 会提示稍后再试。`download_dir` 非空时也作为缓存目录。缓存或歌词请求失败可在 `status --json` 的 `background_error` 中查看，之后可重试。

桌面歌词是黑底窗口，支持中文及翻译，不依赖原 Python / Qt 服务。窗口不播放声音、不占用媒体按键。通知是否显示取决于系统权限和勿扰设置；桌面功能不可用时仍可使用终端播放器。

macOS 将 `global_hotkeys` 设为 `true` 后，daemon 会启动独立的 Raku 原生快捷键辅助进程，可控制 daemon 中的播放；按 `q` 退出时会随 daemon 一起关闭。默认 `global_play_pause` 为 `<ctrl><alt>p`，`global_next` 为 `<ctrl><alt>j`，`global_previous` 为 `<ctrl><alt>k`。支持 Ctrl、Alt / Option、Cmd / Super、Shift、字母、数字、方向键及 F1–F20，使用美式键盘的物理键位；单项设为 `""` 可禁用。必须包含 Ctrl、Alt 或 Cmd。快捷键重复或被占用时，可通过以下命令查看状态，播放仍可继续：

```sh
musicbox hotkeys status --json
```

辅助进程会随 daemon 停止而退出，daemon 意外退出时也会自动释放快捷键。Linux 暂未接入原生全局快捷键，可在桌面快捷键工具中绑定 CLI 的 `toggle` / `next` / `prev`。

运行目录默认是 `${XDG_RUNTIME_DIR:-/tmp}/netease-musicbox-raku-UID`，可用 `MUSICBOX_RUNTIME_DIR` 单独指定；同时运行多个隔离实例时，两项环境变量都要区分。daemon 通过受权限保护的 Unix socket 接收一行一个 JSON 的请求。

显式导入 Python 配置、数据库、Cookie：

```sh
musicbox daemon stop
musicbox migrate --from /path/to/python-musicbox-data
```

仅复制源目录中存在的 `config.json`、`database.json`、`cookie.txt`。任一目标文件已存在时拒绝导入，不修改源文件。支持旧版 `collection_name` / `collection_songs` 分组收藏，界面展开为去重后的歌曲列表，并保留原分组数据。删除收藏会移除各分组内相应歌曲的引用。

## CLI 输出与下载

`musicbox --help` 列出命令。`--json` 成功时在 stdout 输出 `{ "ok": true, "data": ... }`；失败时在 stderr 输出错误对象。退出码：0 成功、1 普通错误、2 参数错误、3 未登录、4 daemon 不可用、5 不支持、10 缺少确认选项。

控制命令支持 `--dry-run` 预览 RPC、`--no-daemon-autostart` 禁止自动启动后台。清空队列和登出需要 `--yes`。

```sh
musicbox play --songs 33894312 186016 --dry-run --json
musicbox download --songs 33894312 --path ./downloads
musicbox queue clear --yes
```

下载采用流式写入临时文件，完成后重命名，拒绝覆盖已有目标文件。试听结束与完整歌曲结束分别处理，提前结束会尝试刷新一次链接，避免持续重播试听片段。

API、下载、缓存和音频播放支持 HTTP CONNECT、SOCKS5 代理；HTTP 使用 Basic 认证，SOCKS5 支持无认证及用户名 / 密码认证。HTTPS 在隧道内继续执行证书与主机名校验。`socks5://` 和 `socks5h://` 都在代理端解析目标域名。

`proxy` 留空时读取 `http_proxy` / `https_proxy`，其次对应的大写变量，再回退到 `all_proxy` / `ALL_PROXY`。`no_proxy` / `NO_PROXY` 支持 `*`、域名、子域名及带端口的主机 / IPv6 地址。显式代理也遵循这些排除规则，`proxy: "direct"` 则忽略全部代理环境变量。

```json
{"proxy": "http://127.0.0.1:7890"}
```

也可使用 `socks5h://user:password@127.0.0.1:1080`，用户名和密码中的特殊字符需按 URL 编码。只使用代理时，音频后端通过带随机路径的本机转发地址访问音频，外部连接由 Cro 建立；支持 Range、HEAD 和分块流，切歌或停止后关闭连接。本机地址只监听 `127.0.0.1`，不会成为通用代理。

暂不支持 `https://` 代理服务器、SOCKS4、NTLM / Negotiate 或 PAC。域名解析失败时会丢弃当前 HTTP 客户端，短暂等待后使用新客户端重试一次；两次都失败时显示中文网络提示，后续请求仍可重试。仅对建立连接前的 DNS 失败重试，不重放证书错误、权限错误或发送后断开的请求。网络接口可能随网易云服务变动。

TUI 浏览排行榜和歌单时只加载歌曲信息，选择播放后再获取播放地址。歌单详情接口发生 DNS 解析失败时，改用 `music.163.com` 的 WEAPI 读取同一歌单；备用请求也失败时仍显示错误，不缓存为空列表。浏览缓存与含播放地址的缓存分开保存。

## 致谢与许可

Python 版 NetEase-MusicBox / NEMbox（MIT）与 ohmycloud 早期 Raku 实现提供了行为与协议参考。加密测试向量来自本地 Python 参考实现。原始 MIT 版权声明保留在 `LICENSE`。
