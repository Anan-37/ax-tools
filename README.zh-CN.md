# ax

**给 AI agent 用的 macOS 界面之眼和手**——零依赖的 Swift CLI：读、找、点、验任意 App 的界面元素。

AppleScript 读不进去的地方它也能读：抖音、ChatGPT 这类 WebView 界面，浏览器里的网页元素也行（`./ax Safari`）。一个二进制，只用系统框架。

中文 | [English](README.md)

## 30 秒上手

**拿二进制：** 去 [Releases](../../releases) 下载 `ax` 和 `axcheck`，或者自己编译 `ax`：`swiftc -O ax.swift -o ax`（要命令行工具，不用 Xcode）。

```bash
chmod +x ax axcheck

# 1. 看这个 App 的界面是不是对辅助功能开放，再读它
./axcheck Safari                       # 「AX 可读（N 行）」→ 能用
./ax Safari --refs                     # JSON：ref / role / name / x,y,w,h

# 2. 找一个元素，点它，确认界面变了
./ax find Safari 登录                  # 输出 ref
./ax click Safari 登录 --verify        # 点下去，等界面文字变化
```

如果 macOS 拦着不让运行下载的二进制（「来自身份不明的开发者」），清掉隔离标记：`xattr -d com.apple.quarantine ./ax`。

只在 **macOS arm64（Apple Silicon）** 实测，Intel 没测过。暂时没有 `--version`；报问题时请附上 commit SHA 或 Release 标签。

## 权限

系统设置 → 隐私与安全性：

- 读、点 → **辅助功能**
- `pos` / `move` / `drag` / `scroll` → **输入监控** 或 **辅助功能**
- `shot` → **屏幕录制**

给运行 `ax` 的终端（或宿主 App）开权限，改完要重启那个终端。

## 示例

```bash
./ax 抖音                                  # 看当前页面文本
./ax find 抖音 推荐                        # 找到「推荐」链接的 ref
./ax click 抖音 推荐 --verify              # 点击并确认页面切换
./ax click-at 抖音 301 210 --verify        # 按坐标点击
./ax scroll -600 --at 800 500              # 在指定位置向下滚一屏
./ax shot /tmp/screen.png                  # 截全屏
```

## 命令表

```bash
./ax <App>              # 读当前窗口的文本（每行文本，菜单除外），浏览器则读当前网页
./ax <App> --refs       # 读 JSON：每项带 ref、role、文本、坐标
./ax <App> --tree       # 读缩进的完整层级树（加 --json 得 nodes: depth/role/name/ref）
./ax <App> --menus      # 连菜单栏一起读
./ax <App> --limit 500  # 最多收集 500 个可点元素（默认 3000）
./ax find <App> <名字> [--role AXLink]   # 按名字/角色找元素，输出 ref
./ax click <App> <ref|名字> [--verify [--wait ms] [--expect 文] [--expect-not 文]] [--no-restore] [--json]
./ax click-at <App> <x> <y> [--verify [--wait ms] [--expect 文] [--expect-not 文]] [--double] [--right] [--json]
./ax type <App> <文本> [--window <号>] [--verify [--wait ms] [--expect 文] [--expect-not 文]] [--json]   # 打字；中文走剪贴板+⌘V，随后还原剪贴板
./ax key <App> <组合> [--window <号>] [--verify [--wait ms] [--expect 文] [--expect-not 文]] [--json]   # 例：ax key Safari cmd+l / ax key 计算器 return
./ax keydown <App> <组合> [--window <号>] [--json]   # 按住不松（例 shift+a），之后 ax keyup 同一个组合松开
./ax mousedown | mouseup [--right|--middle] [--at <x> <y>] [--json]   # 在当前指针处按住/松开鼠标（全局逻辑坐标）
./ax apps [--json] | ./ax launch|activate|show <App> [--json]   # 列运行 App / 打开 / 置前 / 取消最小化+置前
./ax actions <App> <ref|名字> [--window <号>] [--json]   # 列该元素原生的 AX actions（如 AXPress / AXShowMenu）
./ax action <App> <ref|名字> <AXAction> [--window <号>] [--verify] [--json]   # 执行一个原生 AX action
./ax setval <App> <ref|名字> <文本> [--window <号>] [--verify] [--json]   # 直接写 AXValue（只对可写控件有效）
./ax select <App> <ref|名字> <文本> [--prefix 文] [--suffix 文] [--cursor before|after] [--window <号>] [--json]   # 默认选第一次出现；--prefix/--suffix 限定上下文（要把空格一起写）；--cursor 设 0 长光标
./ax at <App> <x> <y> [--window <号>] [--json]   # 这个坐标下是什么 AX 元素；--window 时 x,y 是窗口截图 px
./ax waitfor <App> <文字> [--window <号>] [--timeout ms] [--role AX...] [--json]   # 等元素出现，默认最多 5000ms
./ax hover <App> <ref|名字> [--window <号>] [--json]       # 把鼠标移到元素中心悬停（指针留那，不自动恢复）
./ax ocr <图片> [--json] | ./ax ocr --window <号> [--json]  # Vision OCR 一步：--window 会先截图；文字+框坐标
./ax pos                          # 打印光标坐标
./ax move <x> <y>                 # 移动光标
./ax drag <x1> <y1> <x2> <y2> [--no-restore] [--verify] [--window <号>]   # 从 A 拖到 B；加 --window 时坐标是窗口截图 px
./ax scroll <dy> [--at <x> <y>] [--window <号>]   # 滚轮，负数向下；--window 时 --at 是窗口截图 px，不给 --at 滚窗口中心
./ax windows <App> [--json]        # 列该 App 的窗口（窗口号/在屏/位置大小/标题）
./ax shot [<path>] [--window <号>]  # 截全屏；--window 只截指定窗口（无阴影）
./ax <App> --window <号|latest|prev> [--refs]  # 只读这个窗口的界面树（find/click/--verify 同样可加 --window）；latest/prev 由 click --follow 记下
./ax click-at <App> <x> <y> --window <号>  # x,y 是窗口截图的像素坐标（0,0 在左上）
./ax grid [<path>]                # 截全屏并叠加坐标网格（100pt 一格，带刻度），看图直接报坐标
./ax scale                        # 主屏逻辑尺寸 / 缩放比 / 像素尺寸（截图坐标换算用）
./ax -h                           # 用法一览
```

## 说明

- `App` 用显示名，如 `抖音`、`ChatGPT`
- select 的 --prefix/--suffix 是严格紧邻的上下文（含空格；例 --prefix 'alpha '）；--cursor before|after 设 0 长选区。keydown/keyup 要写同一个组合（如 shift+a），分开打 keydown shift 再 keydown a 不会被识别为 Shift+a。mousedown/mouseup 是全局鼠标，用当前光标位置或 --at；不涉及 --window。apps/launch/activate/show 是 App 级操作；launch 调 /usr/bin/open -a（本地化显示名如「预览」可能不识，用可被 LaunchServices 接受的 App 名如 Preview）。
- `--window <号>`：先用 `./ax windows <App>` 拿窗口号。读树、find、click、click-at、verify、type、key 都被限制在这一个窗口；窗口号不是这个 App 的会直接报错。`drag` / `scroll` 也支持 --window（此时坐标是窗口截图像素；scroll 不给 --at 就用窗口中心）。
- click / click-at 默认自动找新窗：点前记窗口号，点后每 40ms 看一次、最多等 500ms（--follow-wait <毫秒> 可调，0–5000）；同 App 和跨 App 新窗都看，会打印 `→ 新窗口 #号 《标题》 所属App`。**只有 1 个可信候选**（同 App、点前/点后的前台 App、或该 App 的主/焦点窗口）才把 latest 写给新窗所属 App 的 `--window latest`；多个候选或都不可信时只打印候选，不写 latest。`--no-follow` 关闭；跨 App 新窗若 500ms 后才出会漏（可把 --follow-wait 调大）。同一 App 的旧 latest 还活着时，再跟上一个新窗会把旧窗口号存成该 App 的 `--window prev`（只存一档，不是历史栈）。用 `--window latest` / `--window prev` 前会校验窗口还在、且属于这个 App，不满足就报错。`./ax <App> --window prev [--refs]` 可读回上一个窗口。
- `shot --window <号>` 的输出会打印 `frame=… pt image=… px scale=…`；`click-at --window` 吃的是这张窗口截图的像素坐标，工具自己换算，不用再除 2（Retina）。`shot` 窗口截图用 `screencapture -o -l`（无阴影）。
- `ax windows` 只列普通（layer 0）、至少 40×40 的窗口，`在屏` 列是 on/off；--json 输出 `{"windows":[...]}`。
- `click` 物理点击元素中心（CGEvent），点完默认把光标挪回原处
- `type` 通过剪贴板粘贴文本（中英文都可以，原剪贴板会还回去）；`key` 按一次键或快捷键，修饰键支持 cmd / shift / ctrl / alt(opt) / fn，用 `+` 连接（如 `cmd+shift+t`），键名有 a-z、0-9、return、tab、space、esc、delete、方向键、F1-F12 等。
- `type` / `key` 传了 `--window` 会先让它到前台、设为 Main/Focused 窗口并 AXRaise，再送键盘；TextEdit 双文档下用 --window 分别投向两个窗口实测都能准确落到目标。不传则把该 App 激活到前台再发。
- `--verify` 点完后轮询重读界面（每 100ms 一次）：默认等到文本变了就 ok；用 `--expect <文字>` 等它出现、`--expect-not <文字>` 等它消失（可多次，全部满足才算 ok）。JSON 的 verify 对象有 `ok` / `changed` / `added` / `removed`
- `--no-restore` 不恢复光标（`click` / `drag` 都支持）
- `--json` 只输出一行 JSON（`click` 输出元素 JSON，`click-at` 输出点击结果 JSON），便于脚本解析；默认 follow 的 `follow` 对象和 `--verify` 的 `verify` 对象也合并在这同一个 JSON 对象里（不再多打一行）。
- `--wait ms` 配合 `--verify`：最长等多少毫秒（轮询，满足即刻返回），默认 800；到点不满足则 `ok:false` 且进程 exit 1。`--expect` 自动带上 verify
- `actions` / `action` 是原生的 AX action 接口（AXUIElementCopyActionNames / AXUIElementPerformAction）：能不能做取决于该控件支持哪些 action。`setval` 直接写 AXValue，失败多半是只读/不可写，可改用 `type`；`select` 改 AXSelectedTextRange 并回读 AXSelectedText 验证。
- **ref 不是永久快照**：每次调用都会重新走树，ref 是遍历序号。树没变（例如 find 完立刻 actions/click）时可以接着用；界面变了就要重新 `--refs` / `find`，旧 ref 可能对到别的元素（同 CUA 的 stale snapshot）。现在每次读都会算元素签名存 `/tmp/ax-snap-<pid>-<窗口>.txt`，下次发现界面变过会在 stderr 打 `ax: 提示：界面自上次读后变过，旧 ref 可能已失效，请重新 --refs`；`--refs --json` 也多了 `snapshot` 字段（hash）。
- `at` 调 AXUIElementCopyElementAtPosition 返回该点下的元素 role/subrole/name/actions/框（--window 时坐标按窗口截图 px 换算，逻辑同 click-at）；元素碰不到就 exit 1。
- `waitfor` 先立即查一次；没有就给该 App 挂 AXObserver（窗口创建/焦点/值/标题/布局/选中文本/激活/移动等通知），收到通知就从当前窗口重新 walk 找名字包含给定文字的项；同时每 0.2s 醒一次。--timeout 默认 5000ms；找到输出 item JSON 加 found/waitedMs/ok，超时 exit1 并（--json 时）输出 found:false/ok:false/timeout:true。
- `hover` 只移动真实鼠标并发 mouseMoved 到元素中心，**不会自动挪回去**（不然悬停就没了）；需要的话自己 `./ax move x y`。`ocr` 走系统 Vision，中英识别；--window 一步会先截该窗口到 `/tmp/ax-ocr-<号>.png` 再识别；--json 每行有 text/confidence/x/y/w/h（x/y 是图片像素坐标，w/h 是框）。
- `--double` / `--right` 只在 `click-at` 生效：双击 / 右键
- `drag --verify` 用「拖前/拖后截图像素对比」判断有没有变化，是近似值
- 窗口号 ↔ AXWindow 的对应：先用 `_AXUIElementGetWindow`（私有 API）直接取 AXWindow 的 CGWindowID；失败才退回原来的 frame 差 ≤30 匹配。这样 Stage Manager 下缩略窗 CG 101×139pt / AX 905×701pt 也对得上。

## 已知情况

- 只输出一行 `AXApplication :: <名字>`、没有窗口内容时，多半是那个窗口被最小化了，AX 不暴露最小化窗口；先点开窗口再读。
- `click-at`、`drag`、`scroll` 动的是**真实鼠标**：点错/拖错地方会真的生效，按坐标操作前先确认位置。
- FlClash 这类 Flutter 应用不向辅助功能暴露控件（`--refs` 为空），只能按坐标点。
- Retina 屏上 ax 用的是逻辑点（如 1470x956），全屏截图是物理像素（如 2940x1912）：要按截图上量到的像素点，先 `./ax scale` 拿缩放比（一般是 2）再除。**窗口模式不用手算**：`./ax shot <path> --window <号>` 会打印 pixel scale，`click-at <App> <x> <y> --window <号>` 直接用窗口截图的像素坐标（0,0=图左上）。
- 浏览器里读得到网页元素（`./ax Safari`），读不到「网页外面」的系统界面。
- `grid` 截图的刻度是逻辑点（与 `click`/`click-at` 的坐标同一套），看图找格子直接报数就行，不用再除缩放比。

## 先判断：该不该用 AX

操作任何 App 之前，先跑 `./axcheck <App>`：

- 输出「AX 可读（N 行）」→ 直接用 `./ax <App>` 读、`find`/`click` 操作
- 输出「AX 只有 N 行 / AX 超时」→ 这个 App 读不到，改用截图 + OCR（`ax shot` 或系统截图），Electron 应用可以带 `--force-renderer-accessibility` 重开试试：
  `open -a <App> --args --force-renderer-accessibility`

已知：学习通（Electron）启动阶段 `ax` 会卡 60 秒，登录并稳定后能读 400+ 行；所以别在刚启动时下结论。
- 窗口号 ↔ AXWindow 的对应：先用 `_AXUIElementGetWindow`（私有 API）直接取 AXWindow 的 CGWindowID；失败才退回原来的 frame 差 ≤30 匹配。这样 Stage Manager 下缩略窗 CG 101×139pt / AX 905×701pt 也对得上。

## 安全：确认和日志

- 不做按 App 的授权；普通点击/打字/按键直接执行。
- 危险动作（target 文字含 发送/提交/发布/删除/清空/移除/付款/支付/购买/下单/转账/注销/解绑/重置/退出登录/举报/拉黑 等英文字，或你传了 --danger）**默认不执行**：exit 2，stdout 输出 {"ok":false,"blocked":"needs-confirmation","action":...,"app":...,"target":...,"hint":...}。Agent 在聊天里把这条动作发给用户确认；用户同意后，同一条命令加 --confirmed 重跑一次才执行。
- --dialog：改弹 Mac 本地「ax 危险动作确认」对话框（允许一次/取消），只在人坐在电脑前时用；远程手机看不到。
- 每次 click / click-at / type / key 都会写一行 JSONL 到 ~/Library/Logs/ax/actions.jsonl（ts, action, app, window, target, ok, verifyOk）；用 ./ax log [N] 看最近 N 条。只记本地，不上传。

## 许可和参与

MIT，见 [LICENSE](LICENSE)。Copyright (c) 2026 anan。

欢迎 issue 和 PR。这是个人项目，不保证响应时间；不破坏已有命令、说得清的改动都欢迎。
