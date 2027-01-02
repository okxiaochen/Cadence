<p align="center"><img src="Cadence/Resources/Assets.xcassets/AppIcon.appiconset/icon_256.png" width="128" alt=""></p>
<h1 align="center">Cadence</h1>
<p align="center">macOS 上的任务和日历，你在用的 AI 也能直接操作。</p>
<p align="center"><a href="README.md">English</a> · <b>简体中文</b></p>

<p align="center"><img src="docs/images/demo-zh.gif" width="900" alt="23 秒演示：把任务拖到明天、点开卡片、AI 在终端里排好另一个任务、在手机上勾掉一个"></p>

<p align="center"><sub>画面是真实的 app，任务是编的。命令和输出都是真跑出来的，只是打字的“AI”是演示。</sub></p>

任务和日历放在一个窗口里，哪件事需要定时间，就把它拖到日历上。如果你已经在用 Claude 这样的
AI，它也能做同样的事：记任务、找空闲时间、安排这一周，结果直接出现在你打开的窗口里。

app 里没有内置 AI，也不用注册账号。免费，开源。

## 功能

- **任务和时间在一起**：左边是项目、标签、备注和子任务，右边是日历。拖到某一天就排好了。
- **用你现有的 AI**：通过终端命令或 MCP 接入。Claude 在 Mac 上、手机上都能用。
- **空闲时间是算出来的**：`cadence free` 根据已有安排算出哪里有空，AI 不用猜。
- **随手记**：在任何地方按 ⌥Space，输入 `给银行打电话 tomorrow 2pm #杂事 ~15m`。
- **看得到 Apple 日历**：会议和任务显示在一起，点开能看地点、参与者和备注。
- **同步到“提醒事项”**：未完成的任务可以同步到系统的提醒事项列表，在那边勾掉，这边也会完成。
- **重复任务**：`every weekday`、`every 2 weeks on monday`、`every month on the 1st`。
- **计时和每周回顾**：看看时间花在哪，拖下来的事逐条决定怎么办。
- **菜单栏**：点一下就能看今天、某个项目或某个标签。
- **iPad 和手机**：用浏览器打开同一个 Cadence，不用密码。用了自己的服务器，还能收到[通知](docs/server.md#notifications)。
- **数据是你的**：任务存在你 Mac 上的一个文件里。要不要用服务器由你定，服务器也是你自己的。

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/window-dark.png">
  <img alt="Cadence 窗口：左边是项目和标签，中间是今天的任务，右边是这个月的日历" src="docs/images/window-light.png">
</picture>

## 安装

需要 macOS 15 或以上。

1. 从[最新版本](https://github.com/okxiaochen/Cadence/releases/latest)下载 zip 并解压。
2. 把 Cadence 拖进“应用程序”文件夹。
3. 打开它。因为没有经过苹果公证，第一次会被 macOS 拦住。到**系统设置 → 隐私与安全性**，往下拉，点**仍要打开**。

也可以在终端里解除：

```sh
xattr -dr com.apple.quarantine /Applications/Cadence.app
```

之后有新版本时它会提示你，点一下就能安装，而且只接受带 Cadence 签名的版本。

## 让你的 AI 来用

| 你的 AI | 怎么接入 | 怎么设置 |
|---|---|---|
| **能运行命令**，比如 Claude Code | `cadence` 命令 | Settings › Planning › Command line › **Install** |
| **是 Mac 上支持 MCP 的 app** | 由那个 app 启动 `cadence mcp` | 命令填 `/usr/local/bin/cadence`，参数填 `mcp`（[详细说明](docs/command.md#as-an-mcp-server)，英文） |
| **在手机或网页上**，比如 Claude | `https://你的服务器/mcp` | 先有[自己的服务器](#自己的服务器)，再按下面三步做 |

然后直接说：“周五前帮我找 90 分钟写定价页文案，不要晚上。”

`cadence schema` 一次就能列出所有命令，AI 看完就会用，不用另外教。通过 MCP 接入的 AI 不能永久删除任何东西。

### 在手机上接入 Claude

1. 在 Mac 上打开 Settings › Devices › AI, over MCP，点 **Copy** 复制地址。
2. 在浏览器里打开 Claude 的 [Customize › Connectors](https://claude.ai/customize/connectors)，点 **Add** › **Add custom connector**，贴上地址，再点 **Connect**。之后手机上的 Claude 也能用。
3. 你自己的服务器会打开一个页面，说明是谁在请求，点 **Allow**。

## 在其他设备上用

<p>
<img width="32%" alt="iPhone 上今天的任务" src="docs/images/iphone-list.png">
<img width="32%" alt="iPhone 上的月历，下面是每天的任务" src="docs/images/iphone-month.png">
<img width="32%" alt="iPhone 上打开的一个任务" src="docs/images/iphone-task.png">
</p>

iPad 和手机用浏览器打开，添加到主屏幕后就像一个 app。在 Settings › Devices 里用链接或六位数字添加一次就行，随时可以移除。

| 你的情况 | 要设置什么 |
|---|---|
| 只有一台 Mac | 什么都不用 |
| 在家还有 iPad 或手机 | Mac 上的 Settings › Devices，Mac 醒着就能用 |
| 在外面、Mac 关着也要用 | 一台自己的服务器 |

### 自己的服务器

可以放在 Fly、一台能 SSH 的 Linux 机器，或者任何能跑 Docker 的地方，步骤见 [docs/server.md](docs/server.md)（英文）。用了服务器，每台 Mac 上仍然有全部任务，断网照常用，连上后自动同步。

## 隐私

- 任务存在 `~/Library/Application Support/Cadence/`，更新或重装 app 都不会动它。
- 没有任何统计。只有检查更新时访问 GitHub，以及连接你自己设置的服务器。
- 日历和提醒事项只在你开启时才请求权限。会议只有你同意才会发到你的服务器。
- 只有你接入的 AI 才看得到任务。它读到的内容怎么处理，由那个 AI 自己的条款决定。

## 已知限制

- 界面只有英文，输入日期也只认英文，比如 `tomorrow 2pm`。任务内容用中文没有问题。
- 只适合一个人用，没有共享和团队功能。
- iPad 和手机要能连上你的 Mac 或服务器才能用。
- 在 Mac 上，`cadence free` 只算 Cadence 里的安排，不算 Apple 日历里的会议，因为 macOS 不让命令行读取日历。用服务器的话可以一起算。

## 从源码编译

需要 Xcode 和 [XcodeGen](https://github.com/yonaskolb/XcodeGen)。

```sh
brew install xcodegen
git clone https://github.com/okxiaochen/Cadence.git
cd Cadence
xcodegen generate
open Cadence.xcodeproj
```

## 许可证

[MIT](LICENSE)
