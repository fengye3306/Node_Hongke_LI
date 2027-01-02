# LinuxCNC 框架解析

**学习进度　29 / 40，Q30 追问待答。**　沿着一次点动请求和一段自动加工程序，追踪控制命令如何从界面走到实时运动层。

| 章节 | 复习时先问自己 |
|---|---|
| 第一章 · Q1～Q5 | 哪些是进程，哪些是模块，谁把它们组装起来？ |
| 第二章 · Q6～Q10 | 界面发出请求后，怎样知道控制端处理到了哪一步？ |
| 第三章 · Q11～Q15 | 共享内存怎样跨越实时边界，谁可以等，谁必须准时继续？ |
| 第四章 · Q16～Q20 | 解释器、执行器和 Motion 的进度为什么可以不同？ |
| 第五章 · Q21～Q25 | 同一行 G 代码为何能产生不同终点？加工和预览如何共用解释器？ |
| 第六章 · Q26～Q30 | 一个终点如何变成每拍的关节给定？跟随误差用哪份给定计算？ |

## 第一章　整体架构与分层设计

**界面只发出一次“向右点动”的请求，接下来每隔 1 ms，是谁在更新电机的位置指令？**

沿着这条命令看 LinuxCNC，先分清三个问题。**谁负责这件事？它在哪里运行？它和其他部分怎样交换数据？** 读源码时，先找到职责边界，再决定要不要进入具体函数。

本文依据本地 LinuxCNC [2.10.0~pre2 源码快照](https://github.com/LinuxCNC/linuxcnc/blob/56a6aefab27dc303d65173bf9620dcdc05aa6802/VERSION)（提交 `56a6aef`），以 `milltask` 和 `motmod` 的常见组合为例。其他版本的进程划分可能不同。下图只画标准运动命令和反馈的主路径。

~~~text
用户界面或控制程序           Gmoccapy、AXIS、自研 Qt、Python
             │ 操作请求             ↑ 汇总状态、错误
             ↓                     │
          NML 命令、状态与错误通道
             ↓                     ↑
Task 任务层（milltask）      判断当前能做什么，安排执行顺序
             │ 运动命令             ↑ 运动状态
             ↓                     │
          Task 与 Motion 的共享内存
             ↓                     ↑
Motion 实时运动层（motmod）  周期更新轨迹、关节给定并检查反馈
             │ 关节给定             ↑ 关节反馈
             ↓                     │
          HAL 引脚与信号
             ↓                     ↑
硬件驱动或仿真组件           对接真实设备，或在软件中构造反馈
~~~

**读图时先记住两点。** 箭头表示数据流，方框的数量不能用来数进程。HAL 还可以连接其他组件，例如 Task 的换刀、冷却引脚。RTAPI 为实时组件提供线程、计时、共享内存等底层接口，它们都不只服务于图中的某一步。

### Q1　界面卡住 500 ms，为什么运动控制也可能受影响？

假设第一版程序只用一个线程，依次处理按钮、读取程序文件、计算运动和收发设备数据。现在读文件占用了 500 ms，运动控制原本每 1 ms 就要执行一次。这段等待跨过了约 **500 个控制周期**。同一线程被文件读取占住，就无法按原定节拍执行控制工作。

把界面和控制工作放到不同线程，可以让它们分别接受调度。若两者仍在同一进程中，界面线程的严重内存错误依然可能让整个进程退出。这是另外一个问题。

| 概念 | 它回答什么问题 | LinuxCNC 里的例子 |
|---|---|---|
| 进程 Process | 谁拥有地址空间和运行资源？ | 图形界面与 `milltask` 通常是不同进程 |
| 线程 Thread | 哪些工作按什么节拍执行？ | `servo-thread` 周期执行排入其中的实时函数 |
| 模块 Module | 哪一组代码实现某项功能？ | G 代码解释器、轨迹规划器、运动学模块 |
| 分层 Layer | 谁做决定，谁提供服务，彼此依赖什么？ | Task 协调任务，Motion 推进实时运动 |

分离进程有助于隔离私有内存。独立线程能否按时运行，还取决于调度、计算耗时和资源竞争。实时性和故障隔离需要分别验证。

<details class="review">
<summary><strong>想一想</strong>　把文件读取搬到同一进程的后台线程后，界面不再卡顿。能据此证明控制线程每 1 ms 都准时执行、后台线程崩溃也不会影响它吗？</summary>

<p>两件事都还没有证明。界面流畅只说明界面线程能够及时处理事件。控制线程有没有错过截止时间要看周期记录。同一进程内的线程共享地址空间，严重错误仍可能影响整个进程。</p>
</details>

### Q2　源码里有五个模块，运行时就要启动五个进程吗？

看一眼 [Task 的构建清单](https://github.com/LinuxCNC/linuxcnc/blob/56a6aefab27dc303d65173bf9620dcdc05aa6802/src/emc/task/Submakefile#L13-L37)。把哪些源文件和库组合成一个程序，往往比看目录名更能说明进程边界。

| 在本版本的 `milltask` 中 | 负责什么 |
|---|---|
| Task 主循环 | 接收用户命令，检查状态和模式，安排各项动作的先后与等待条件 |
| G 代码解释器 | 理解程序中的指令、坐标和模态，产生标准加工动作 |
| Canonical 接口 | 把标准加工动作转换为任务执行所需的命令 |
| 辅助 I/O 控制 | 协调换刀、冷却等动作，通过 HAL 引脚交互 |
| Motion 的用户态接口 | 把运动请求写入共享内存，读回实时运动状态 |

解释器和 Task 需要频繁交互，直接在进程内调用很方便。普通手动点动可以绕过 G 代码解释，执行一段 G 代码则需要解释器。两条路径都能把运动请求交给 Motion。

这里最容易看错的是最后一行。构建清单中有 `emc/motion/usrmotintf.cc`，说明 Task 带着访问 Motion 的接口。真正每拍推进运动的控制函数由实时模块导出，交给实时线程执行。

源码对照：[Task 怎样分发命令](https://github.com/LinuxCNC/linuxcnc/blob/56a6aefab27dc303d65173bf9620dcdc05aa6802/src/emc/task/emctaskmain.cc#L15-L34) · [用户态如何接入运动共享内存](https://github.com/LinuxCNC/linuxcnc/blob/56a6aefab27dc303d65173bf9620dcdc05aa6802/src/emc/motion/usrmotintf.cc#L577-L603) · [Motion 导出哪些实时函数](https://github.com/LinuxCNC/linuxcnc/blob/56a6aefab27dc303d65173bf9620dcdc05aa6802/src/emc/motion/motion.c#L1049-L1065)

<details class="review">
<summary><strong>想一想</strong>　进程列表里能找到 milltask，却找不到一个名叫 Interpreter 的进程。能据此判断解释器没有运行吗？下一步该看哪里？</summary>

<p>不能。先查构建清单，看解释器是否以库的形式链接进其他程序。再看 Task 创建和调用解释器的位置。这个版本的默认解释器就在 milltask 内工作，功能独立不要求进程独立。</p>
</details>

### Q3　执行 linuxcnc machine.ini，究竟启动了什么？

先想象把所有初始化都写进 Qt 的 `main()`。第一版可以工作。后来想让 RK3588 不开图形界面也能运行，或者想换成另一套 UI，就得把系统初始化从原来的窗口程序中拆出来。

LinuxCNC 已经把这件事交给启动脚本。命令行里的 `linuxcnc` 对应源码模板 [scripts/linuxcnc.in](https://github.com/LinuxCNC/linuxcnc/blob/56a6aefab27dc303d65173bf9620dcdc05aa6802/scripts/linuxcnc.in#L805-L1027)。读它时，顺着依赖关系看即可。

| 顺序 | 启动脚本组织的工作 | 为什么放在这里 |
|---|---|---|
| 1 | 读取 INI，确定要用的程序、模块和配置文件 | 先知道本次要组装哪台机器 |
| 2 | 启动 `linuxcncsvr`，建立 NML 缓冲区 | 后面的 Task、界面等需要接入这些通道 |
| 3 | 初始化实时环境、RTAPI、HAL，加载轨迹规划与回零模块 | 给后续组件准备运行环境 |
| 4 | 启动配置指定的 Task，常见为 `milltask` | 初始化任务层，提供后续配置依赖的接口 |
| 5 | 执行 HAL 配置，加载运动学、Motion 和所需驱动，连接信号 | 准备好运行组件及数据关系 |
| 6 | 启动实时线程，运行配置指定的显示程序 | 实时函数开始周期执行，用户可以通过前端交互 |
| 7 | 前台显示程序返回后执行清理 | 按启动脚本的流程关闭本次会话 |

这是主流程，省略了可选程序和后续加载的 HAL 文件。**启动顺序和运行时的数据流是两张不同的图。** `linuxcncsvr` 先建立通信缓冲区，不意味着每条点动指令都需要它判断是否合法。

还有一个常被忽略的细节。界面与 Task 可以是不同进程，启动脚本仍然可以把二者的生命周期联系起来。看[脚本末尾](https://github.com/LinuxCNC/linuxcnc/blob/56a6aefab27dc303d65173bf9620dcdc05aa6802/scripts/linuxcnc.in#L984-L1027)，它会等待前台显示程序返回，然后进入清理流程。

<details class="review">
<summary><strong>想一想</strong>　把显示程序改为 dummy，没有任何机床窗口，为什么 Task 和 Motion 仍能启动？此时谁在等待用户退出？</summary>

<p>初始化和加载工作由启动脚本组织，执行到显示程序这一步时，前面的组件已经启动。在这个版本的 dummy 分支中，启动脚本等待终端回车，随后执行清理。</p>
</details>

### Q4　INI 管配置，HAL 管接线，分界在哪里？

把同一个问题分成两句就容易理解了。**这台机床有哪些设定？哪些组件要按这些设定一起工作？**

| 需求 | 先看哪里 | 具体核对什么 |
|---|---|---|
| 把 Gmoccapy 换成 AXIS | INI | `[DISPLAY]` 里的 `DISPLAY` |
| 改变 X 轴速度上限 | INI | `[AXIS_X]` 与相关 `[JOINT_n]`、轨迹限制是否匹配 |
| 声明关节数量、选择运动学 | INI 与 HAL | `[KINS]` 的声明与实际加载的运动学模块是否一致 |
| 改变伺服周期 | INI 与 HAL | `[EMCMOT]` 的 `SERVO_PERIOD` 是否传给了运动模块 |
| 把仿真反馈换成编码器反馈 | HAL 和对应驱动配置 | 谁提供反馈，单位、方向、比例和更新时间是否正确 |

**HAL 为什么像接线？** 组件像器件，Pin 是引脚，Signal 是共用的信号。`net` 把引脚接到信号上。另一个同样重要的问题是先运行谁、后运行谁，这由线程中的函数安排决定。

| HAL 命令 | 做什么 |
|---|---|
| `loadrt` | 加载实时组件 |
| `loadusr` | 启动用户态程序 |
| `setp` | 给可设置的参数或未接信号的输入引脚赋值 |
| `net` | 用一个信号把相关引脚连接起来 |
| `addf` | 将实时函数安排到指定线程及执行顺序中 |

看[仓库里的三轴仿真配置](https://github.com/LinuxCNC/linuxcnc/blob/56a6aefab27dc303d65173bf9620dcdc05aa6802/configs/sim/axis/axis_mm_scurve.hal#L1-L15)。下面只摘取三行，省略了组件加载和其他关节，不能单独运行。

~~~text
addf motion-command-handler servo-thread
addf motion-controller      servo-thread
net x-pos-fb joint.0.motor-pos-fb <= joint.0.motor-pos-cmd
~~~

前两行安排每一拍先处理运动命令，再运行运动控制函数。第三行把关节 0 的位置给定直接接回位置反馈。这里的 `x-pos-fb` 是信号名，`motor-pos-cmd` 提供数值，`motor-pos-fb` 读取它。

~~~text
仿真     Motion 的给定 ──── 共用信号 ────→ Motion 的反馈

实机     Motion 的给定 ──→ 驱动组件 ──→ 伺服与机械
         Motion 的反馈 ←── 驱动组件 ←── 编码器反馈
~~~

实机图以周期同步位置控制为例。驱动组件和必要的换算组件负责把设备数据变成 Motion 约定的关节单位。Motion 可以沿用同一组引脚，无需在运动算法里识别 EtherCAT 主站品牌或编码器型号。

<details class="review">
<summary><strong>想一想</strong>　一个仿真轴每次都能精准到位。只把 INI 中的显示程序改为另一个界面，位置反馈会自动来自真实编码器吗？</summary>

<p>不会。信号仍由原来的给定引脚提供。判断反馈来自哪里，最可靠的起点是沿 motor-pos-fb 所在的信号往回找，直到找到真正写入它的组件。仿真回接能验证软件链路，但没有测到机械运动。</p>
</details>

### Q5　哪些部分可以替换，换了以后谁要跟着改？

把 LinuxCNC 看作一套可组装的控制框架。每替换一个模块，先问它原来向外提供了什么，其他部分又依赖哪些约定。

| 想替换什么 | 可以保留什么 | 新模块要遵守什么 |
|---|---|---|
| 用自研 Qt 界面代替现有 UI | Task、Motion、运动学和底层驱动 | 通过标准控制接口提交请求，读取状态和错误，正确区分请求与完成 |
| 用 EtherCAT 接入真实伺服 | 上层操作逻辑和兼容的 Motion 接口 | 提供约定的 HAL 引脚、单位、方向、时序和故障状态，重新验证设备配置 |
| 为新五轴机构实现运动学 | 通用任务调度和适用的运动控制框架 | 实现需要的坐标与关节变换，匹配关节数量、限位和回零配置 |

以自研 Qt 界面为例。它可以像其他控制前端一样向 Task 发送标准运动请求，通过汇总状态观察运动。Task 通过运动接口与 Motion 交换命令和状态。用户界面也可以接入特定 HAL 信号，但普通点动按钮不需要自己每毫秒计算关节位置。

**回到开头。** 用户按下按钮表达运动意图，Task 判断并分发请求，Motion 在实时线程中逐拍更新关节给定，HAL 把给定和反馈接到具体组件。把不同界面接到相同的控制接口上，这套分工仍然成立。

<details class="review">
<summary><strong>想一想</strong>　一台机床同时提供 Qt 操作界面和 Python 控制程序。如果只有 Qt 按钮检查了“自动加工期间禁止手动点动”，Python 发来相同请求时会怎样？</summary>

<p>Python 请求可以绕开按钮本身的检查。两个入口都要经过的任务控制路径应统一检查模式和状态，实时运动层仍要执行自己的约束。界面可以提前禁用按钮来提示用户。下一章会沿一条点动请求追踪这几处职责。</p>
</details>

---

## 第二章　用户交互层与控制接口

**按下 X+ 以后，界面究竟交出去了什么？** 先只追踪一条普通的连续点动请求。假设同一台机床可以从 Qt 界面或 Python 程序操作，两个入口看到的状态都来自 Task。

### Q6　按钮已经变灰了，为什么 Task 还要检查一次？

界面上次刷新时，机床空闲，点动按钮可用。就在用户点击之前，另一个控制程序启动了自动加工。即使界面完全没有写错，按钮显示的也是上一次读取的状态。

| 谁在判断 | 它能回答的问题 |
|---|---|
| UI | 按最近一次状态，哪些操作适合展示给用户？ |
| Task | 收到这条请求时，机床状态、模式和解释器状态允许处理它吗？ |
| Motion | 在当前运动模式、关节状态和运动约束下，这个动作能执行吗？ |

界面禁用按钮能减少误操作。所有标准命令入口共同经过的 Task 才能统一执行操作规则。即使 Task 同意转交请求，Motion 仍有自己的检查。沿着[点动的派发入口](https://github.com/LinuxCNC/linuxcnc/blob/56a6aefab27dc303d65173bf9620dcdc05aa6802/src/emc/task/emctaskmain.cc#L1156-L1175)和[实时侧点动处理](https://github.com/LinuxCNC/linuxcnc/blob/56a6aefab27dc303d65173bf9620dcdc05aa6802/src/emc/motion/command.c#L907-L973)可以看到这两层。

<details class="review">
<summary><strong>想一想</strong>　Qt 和 Python 同时读到“空闲”。Qt 先启动加工，Python 随后拿着刚才的状态申请点动。谁应该重新看一眼机床现在的状态？</summary>

<p>Task 收到点动请求时要按当时的状态判断。Python 先前读到的“空闲”只描述过去那个时刻，没有为它预留下一次操作的权利。</p>
</details>

### Q7　UI 和 Task 分属两个进程，按钮怎么调用另一边的功能？

在 UI 里调用一次点动接口，外观看起来像普通函数调用。跨过进程边界时，另一边收到的是一条有类型、有字段的消息。以连续点动为例，可以把消息读成下面这张表。

| 消息内容 | 表达的意思 |
|---|---|
| `EMC_JOG_CONT` | 请求连续点动 |
| `joint_or_axis` | 操作哪个关节或坐标轴 |
| `jjogmode` | 编号按关节还是坐标轴解释 |
| `vel` | 请求的有符号速度，正负号给出方向 |

Task 识别消息类型，取出字段，调用运动接口。普通点动不必把按钮先翻译成一行 G 代码，也不要求 UI 每毫秒发一个坐标。停止点动有独立的 `EMC_JOG_STOP` 请求。

源码对照：[点动消息的字段](https://github.com/LinuxCNC/linuxcnc/blob/56a6aefab27dc303d65173bf9620dcdc05aa6802/src/emc/nml_intf/emc.cc#L802-L832) · [Task 如何调用运动接口](https://github.com/LinuxCNC/linuxcnc/blob/56a6aefab27dc303d65173bf9620dcdc05aa6802/src/emc/task/taskintf.cc#L843-L866)

<details class="review">
<summary><strong>想一想</strong>　把按钮文字从 X+ 换成“向右”，Task 需要增加一种中文命令吗？如果把点动速度翻倍，又该改变什么？</summary>

<p>文字是界面的显示内容。按钮仍可提交同一种连续点动消息。速度变化应反映在速度字段里，能否按请求的速度运行还受机床配置和运动约束影响。</p>
</details>

### Q8　为什么命令、状态、错误要分成三条通道？

假设界面每 50 ms 刷新一次。这段时间内，位置从 10 mm 变到 11 mm，用户又先后按下、松开了点动按钮，还出现过一条错误。下一次刷新时，哪些数据只看最新值就够了？

| 通道 | 常见数据方向 | 本例采用的存储方式 | 原因 |
|---|---|---|---|
| `emcCommand` | UI → Task | 队列 | 按下和松开是两个动作，要保留顺序 |
| `emcStatus` | Task → UI | 最新状态快照 | 数显通常想知道现在的位置 |
| `emcError` | 控制端 → UI | 队列 | 后一条消息不应直接覆盖前一条错误 |

打开[示例通信配置](https://github.com/LinuxCNC/linuxcnc/blob/56a6aefab27dc303d65173bf9620dcdc05aa6802/configs/common/linuxcnc.nml#L5-L28)，三条缓冲区都用了 `SHMEM`，但只有命令和错误行写了 `queue`。**共享内存决定数据放在哪里，队列还是快照决定如何保留数据。** 队列有容量，快照也不能代替历史记录。

<details class="review">
<summary><strong>想一想</strong>　界面两次读到的位置都是 10 mm，能证明这 50 ms 内轴没有动过吗？要复盘中间的运动该在哪里记录？</summary>

<p>不能。轴可能先走到 11 mm 又返回。需要在足够快的采样位置按时间保存给定和反馈，例如在实时侧按周期采样并写入缓冲区，再让界面读取历史记录。</p>
</details>

### Q9　显示“发送成功”，距离“轴已到位”还差几步？

假设 UI 发出编号为 42 的运动请求。Task 将处理过的命令序号放进状态消息，前端就能把一次请求和后续状态联系起来。

| 观察到的事实 | 能得出的结论 | 仍需核对什么 |
|---|---|---|
| 命令写入成功 | 消息进入通信通道 | Task 是否处理了它 |
| `echo_serial_number` 变为 42 | Task 已处理到这条命令 | 可能已派发、排队或拒绝，需检查结果 |
| 控制端报告任务完成 | 软件按该命令的规则结束处理 | 该命令的完成条件是什么 |
| 反馈进入目标容差并保持规定时间 | 满足所定义的到位判据 | 反馈是否真的来自要测量的机械部位 |

[Python 接口的发送与等待实现](https://github.com/LinuxCNC/linuxcnc/blob/56a6aefab27dc303d65173bf9620dcdc05aa6802/src/emc/usr_intf/axis/extensions/emcmodule.cc#L927-L969)把两种等待分开了。发送函数会等回显推进，`wait_complete()` 还会结合序号、状态和失败记录判断。若回显已超过自己这条命令的序号，代码还有专门的处理分支。状态通道只提供快照，不能靠它还原每条历史命令的全部执行过程。

<details class="review">
<summary><strong>想一想</strong>　回显已经是 42，界面同时显示错误，轴没有动。回显和拒绝可以同时成立吗？</summary>

<p>可以。Task 必须先处理一条请求，才知道应该拒绝它。回显说明处理到了哪条命令，成功与否还要结合返回状态、失败序号和错误信息。回显本身也不包含编码器位置。</p>
</details>

### Q10　既要知道结果，又不能让界面卡住，怎么安排？

一段运动可能需要两秒。假如按钮回调一直等到运动结束才返回，窗口在这两秒里就很难及时处理重绘、用户输入和错误提示。甚至“发送”接口本身也可能等待回显。

自研 Qt 界面可以这样分工。下面是一种前端设计，LinuxCNC 并未要求所有界面都采用相同线程结构。

~~~text
界面线程   接收点击 → 显示“请求中” → 继续处理窗口事件
              ↓                         ↑
通信工作线程  串行提交请求 → 检查回显、结果、超时 → 发出 Qt 信号
状态显示   定期读取快照，分别显示命令进度、实际反馈和错误
~~~

通信线程如果长时间阻塞在一次等待里，后续请求仍然会积压。可以分步检查状态，在检查之间继续处理允许的请求。还要区分“等待超时”和“命令已取消”，超时只说明在约定时间内没有拿到确定结果。

<details class="review">
<summary><strong>想一想</strong>　发送“相对移动 1 mm”后界面等待超时。若马上原样重发一次，最坏可能走多远？</summary>

<p>假如第一条已经执行，只是确认没有及时到达，第二条又被接受，两次相对移动合计就是 2 mm。应先核对原请求的状态、错误及位置反馈，不能把超时当成从未执行。</p>
</details>

## 第三章　NML 通信与实时边界

**UI 和 Task 可以用共享内存，Task 和 Motion 也用共享内存，为什么还要分两套接口？** 从两个进程恰好同时访问一条命令说起。

### Q11　把数据放进共享内存，另一个进程就能放心读了吗？

假设旧命令是“X 轴，正向 10 mm/s”，新命令是“Y 轴，反向 5 mm/s”。写入者刚改完轴号，还没改速度，读取者就来取数据。它可能拼出一条谁也没发过的命令——“Y 轴，正向 10 mm/s”。

要解决三个不同的问题。

| 问题 | 需要的保证 |
|---|---|
| 两边如何访问同一份数据？ | 约定缓冲区与访问方式 |
| 怎么避免读到半条消息？ | 写入与读取遵循一致的同步协议 |
| 同一条命令会不会重复执行？ | 用命令序号等机制辨认新旧请求 |

UI 和 Task 通过 NML 的通道读写消息，底层缓冲区实现负责协调访问。Task 还要辨认新命令并决定是否允许执行。即便一条命令每个字节都正确，当前机床状态也可能不允许执行它。

<details class="review">
<summary><strong>想一想</strong>　给一条消息增加了序号，写入者先改序号，再改轴号和速度。读取者看见新序号，能立即断定其他字段也写完了吗？</summary>

<p>不能。序号可以标识消息，但必须配合正确的写入、发布和读取顺序，才能判断一份数据是否完整。读到完整消息以后，业务层还要单独判断是否合法。</p>
</details>

### Q12　有 200 种机床命令，换一种通信方式要改 200 次吗？

设想把“连续点动的速度字段”和“怎样通过网络写出字节”写在同一个函数里。新增一种传输方式时，点动、回零、启动程序等命令都要跟着考虑网络细节。LinuxCNC 将这几项职责分开。

~~~text
机床消息层      EMC_JOG_CONT 等类型，描述要做的事和所需字段
                       ↓
NML 消息接口    按通道读写有类型的消息，需要时进行格式转换
                       ↓
CMS 缓冲区接口  提供访问缓冲区的共同操作
                  ↙          ↘
             SHMEM           TCPMEM
            共享内存          TCP 通信
~~~

读源码时，先看[点动消息如何描述字段](https://github.com/LinuxCNC/linuxcnc/blob/56a6aefab27dc303d65173bf9620dcdc05aa6802/src/emc/nml_intf/emc.cc#L826-L832)，再看 [NML 写入时如何调用 CMS](https://github.com/LinuxCNC/linuxcnc/blob/56a6aefab27dc303d65173bf9620dcdc05aa6802/src/libnml/nml/nml.cc#L1576-L1635)。[SHMEM](https://github.com/LinuxCNC/linuxcnc/blob/56a6aefab27dc303d65173bf9620dcdc05aa6802/src/libnml/buffer/shmem.hh#L30) 和 [TCPMEM](https://github.com/LinuxCNC/linuxcnc/blob/56a6aefab27dc303d65173bf9620dcdc05aa6802/src/libnml/buffer/tcpmem.hh#L21) 都继承 CMS。这样，消息定义可以复用，传输方式、配置和故障处理可以分别验证。

<details class="review">
<summary><strong>想一想</strong>　“增加一种夹具命令”和“让现有命令支持一种新传输方式”，你会分别先看哪层代码？</summary>

<p>夹具命令要先明确消息字段、谁有权执行、谁落实动作。新传输方式先看 CMS 的缓冲区实现以及配置如何选择它。前一种改动关系到机床业务，后一种主要关系到消息如何抵达。</p>
</details>

### Q13　既然本机能共享内存，为什么还要启动 linuxcncsvr？

想起第一章的启动顺序。谁先把通信缓冲区准备好，和每条消息经过谁，是两个问题。

~~~text
同一台主机
    UI 进程  ←→  本地 NML 共享缓冲区  ←→  Task 进程
                         ↑
                  linuxcncsvr 建立通道
                         ↕
             配置为远程访问时的网络客户端
~~~

在[这份 NML 配置](https://github.com/LinuxCNC/linuxcnc/blob/56a6aefab27dc303d65173bf9620dcdc05aa6802/configs/common/linuxcnc.nml#L14-L28)中，`emcsvr` 是通道的管理端，Task 和本机前端按 `LOCAL` 方式访问。查看[服务进程初始化](https://github.com/LinuxCNC/linuxcnc/blob/56a6aefab27dc303d65173bf9620dcdc05aa6802/src/emc/task/emcsvr.cc#L108-L161)，能看到它创建通道并运行 NML 服务器。本地 UI 与 Task 可以直接访问共享缓冲区，无需服务器逐条转发。远端进程无法直接映射另一台机器的本地内存，可以通过配置好的网络服务访问消息通道。

<details class="review">
<summary><strong>想一想</strong>　把界面放到另一台电脑上，是否也要把每 1 ms 执行的运动控制线程搬到那台电脑上？为什么？</summary>

<p>不需要。远端界面可以提交操作请求、读取状态。Motion 仍在控制主机按实时节拍执行。远程访问会增加通信延迟，需要单独处理连接中断和状态过期，不能靠界面刷新维持实时周期。</p>
</details>

### Q14　Task 正写到一半，Motion 的下一个周期到了，谁等谁？

界面晚 10 ms 刷新一次，数显通常只会晚一点更新。周期为 1 ms 的实时线程若阻塞 10 ms，等待时间就跨过约 10 个应执行控制计算的时刻。对后者来说，**最坏要等多久**直接影响能否按时完成工作。

LinuxCNC 在 Task 与 Motion 之间使用专用共享内存接口。看命令区两端怎样处理同一把锁。

| Task 用户态一侧 | Motion 实时一侧 |
|---|---|
| 给新命令分配 `commandNum` | 每拍由命令处理函数尝试取锁 |
| 获取锁，复制完整命令，释放锁 | 如果锁正被占用，本次命令处理函数直接返回 |
| 释放锁后，限时轮询 `commandNumEcho` 和处理结果 | 下次调用再试。拿到锁后，按序号识别新命令 |

最容易忽略的地方是 **return 从哪个函数返回**。在[示例 HAL 配置](https://github.com/LinuxCNC/linuxcnc/blob/56a6aefab27dc303d65173bf9620dcdc05aa6802/configs/sim/axis/axis_mm_scurve.hal#L5-L6)里，每拍先运行 `motion-command-handler`，再运行 `motion-controller`。本拍没取到新命令，控制函数仍按线程安排继续运行。这既不会自动取消已有轨迹，也不能保证新请求立即生效。

源码对照：[Task 写完再等回显](https://github.com/LinuxCNC/linuxcnc/blob/56a6aefab27dc303d65173bf9620dcdc05aa6802/src/emc/motion/usrmotintf.cc#L78-L120) · [Motion 取不到锁就返回](https://github.com/LinuxCNC/linuxcnc/blob/56a6aefab27dc303d65173bf9620dcdc05aa6802/src/emc/motion/command.c#L2314-L2323)

<details class="review">
<summary><strong>想一想</strong>　有人提议让 Motion 一直等到拿到锁再运行，这样就绝对不会漏掉这次读取。假如 Task 持锁期间被调度出去，实时周期会依赖谁？</summary>

<p>它会依赖 Task 何时重新获得 CPU 并释放锁。非实时进程一次不可预计的延迟就可能传进实时线程。这里可以使用锁，关键是实时侧获取失败后有明确且迅速的退出路径。</p>
</details>

### Q15　两秒的直线运动，Task 要发 2000 个位置点吗？

假设匀速段长 200 mm，速度 100 mm/s，暂时忽略加减速。走完需要 2 秒。若伺服周期为 1 ms，这段时间约有 2000 个控制周期。

| 分工 | Task 在做什么 | Task 卡顿 20 ms 时 |
|---|---|---|
| 假想方案 | 每拍准备下一个位置点，且没有预存点 | 约 20 拍可能拿不到预期的新目标 |
| LinuxCNC 的协调直线运动 | 提交包含终点、速度和约束等信息的轨迹段 | 已有轨迹足够且其他条件正常时，Motion 仍可按周期推进 |

沿着[用户态直线运动接口](https://github.com/LinuxCNC/linuxcnc/blob/56a6aefab27dc303d65173bf9620dcdc05aa6802/src/emc/task/taskintf.cc#L1517-L1557)往下看，[Motion 把直线交给轨迹规划器](https://github.com/LinuxCNC/linuxcnc/blob/56a6aefab27dc303d65173bf9620dcdc05aa6802/src/emc/motion/command.c#L1086-L1111)，[实时控制函数周期推进轨迹](https://github.com/LinuxCNC/linuxcnc/blob/56a6aefab27dc303d65173bf9620dcdc05aa6802/src/emc/motion/control.c#L1702)。一次提交轨迹段与每拍计算新给定，各有各的节拍。若后续轨迹长期补不上，规划器仍要面对已知轨迹的终点。

**别把两个序号混在一起。** UI 通过 NML 看 `serial_number` 与 `echo_serial_number`，Task 通过运动共享内存看 `commandNum` 与 `commandNumEcho`。它们分属两次交接。一条“运行程序”请求可以产生很多条运动命令。

<details class="review">
<summary><strong>想一想</strong>　Motion 很快就确认一条长直线已成功入队。此刻断言“刀具已经走完 200 mm”，少看了哪两类证据？</summary>

<p>先看轨迹是否真正执行完，再看实际位置反馈是否满足所需精度。入队只说明规划器已经接到这段工作。若反馈采用仿真回接，还无法据此判断真实刀具的位置。</p>
</details>

## 第四章　Task 任务管理与执行调度

**把一段加工程序当成一批工单。** 解释器读懂加工要求，Canonical 接口把标准动作转换成内部命令，队列保存工单，执行器决定何时派发。真正按周期推进轨迹的工作交给 Motion。沿用“工单”的比喻时，要记住一个区别——队列负责保存顺序，执行器才负责检查条件和跟进结果。

### Q16　Motion 已经会走直线了，为什么还需要 Task？

读一小段程序。假设工艺要求主轴到速后才能开始切削。

~~~gcode
G0 X100
M3 S3000
G1 X200 F600
M5
~~~

快速定位、启动主轴、进给切削、停止主轴，这四件事有先后关系。若让 UI 自己安排，换成 Python 就得再实现一次加工流程。若全塞给实时运动控制器，它还得理解界面模式、文件执行和各种辅助设备。

LinuxCNC 把这段工作分给不同层。以 `M3` 与第一段切削进给之间的衔接为例。

| 层次 | 在这个例子里做什么 |
|---|---|
| Task | 按程序顺序组织和派发主轴、进给等命令，检查各自的前置条件 |
| Motion 命令处理 | 若主轴命令要求等待到速，把等待要求传给后续相应的进给轨迹段 |
| 轨迹规划器 | 启动带有到速等待要求的轨迹段前，检查主轴到速状态 |
| HAL 与设备反馈 | 将配置的到速判断结果送入 `spindle.N.at-speed`，其中 `N` 是主轴编号 |

**“已经发出启动命令”和“主轴达到 3000 rpm”是两件事。** 这版源码中，到速输入未连接时默认值为真。仅凭程序继续执行，无法证明硬件真的达速。还要追查这个信号由谁提供、依据什么反馈生成。

源码对照：[主轴命令记录等待要求](https://github.com/LinuxCNC/linuxcnc/blob/56a6aefab27dc303d65173bf9620dcdc05aa6802/src/emc/motion/command.c#L1975-L1980) · [把要求交给进给段](https://github.com/LinuxCNC/linuxcnc/blob/56a6aefab27dc303d65173bf9620dcdc05aa6802/src/emc/motion/command.c#L1086-L1111) · [规划器检查到速](https://github.com/LinuxCNC/linuxcnc/blob/56a6aefab27dc303d65173bf9620dcdc05aa6802/src/emc/tp/tp.c#L3776-L3793) · [到速引脚默认值](https://github.com/LinuxCNC/linuxcnc/blob/56a6aefab27dc303d65173bf9620dcdc05aa6802/src/emc/motion/motion.c#L743-L745)

<details class="review">
<summary><strong>想一想</strong>　界面显示目标转速 3000 rpm，程序也已进入进给段。要证明主轴当时确实到速，你会查哪条数据？</summary>

<p>查当时的实际转速反馈，再沿 HAL 连接核对到速输入由谁产生、它采用什么容差。目标转速只说明控制端提出了什么要求，未接线的到速输入也可能显示为真。</p>
</details>

### Q17　为什么“自动模式”和“正在加工”要分开记录？

选择自动模式，装入程序，尚未按下运行键。此时机床可以处于 `ON`，操作模式为 `AUTO`，解释器仍是 `IDLE`。按下运行键后，解释器可以进入 `READING`，前两个值都不需要改变。

| 状态维度 | 回答的问题 | 示例 |
|---|---|---|
| `state` 机床状态 | 机床控制系统当前处于什么状态？ | `ESTOP`、`OFF`、`ON` |
| `mode` 操作模式 | 通过哪种方式组织操作？ | `MANUAL`、`AUTO`、`MDI` |
| `interpState` 解释器状态 | 程序读到了什么阶段？ | `IDLE`、`READING`、`PAUSED`、`WAITING` |
| `execState` 执行器状态 | 当前命令还在等什么条件？ | `DONE`、`WAITING_FOR_MOTION`、`WAITING_FOR_DELAY` |

Task 从前三个维度构造一次决策所需的 `Situation`。回到第二章的点动按钮，本版本对普通点动请求的直接派发条件是 `s.manual || s.mdi || s.autoIdle`。其中 `||` 表示“或”，每个条件内部都已检查机床为 `ON`。

| 同样收到点动请求 | Task 的直接派发判断 |
|---|---|
| 机床关闭，即使界面显示手动模式 | 不通过 |
| 机床开启，手动或 MDI 模式 | 通过此处检查 |
| 机床开启，自动模式，解释器空闲 | 通过此处检查 |
| 机床开启，自动模式，解释器正在读取、暂停或等待 | 不通过 |

这里讨论的是[当前版本的状态组合](https://github.com/LinuxCNC/linuxcnc/blob/56a6aefab27dc303d65173bf9620dcdc05aa6802/src/emc/task/emctaskmain.cc#L701-L736)和[命令派发判断](https://github.com/LinuxCNC/linuxcnc/blob/56a6aefab27dc303d65173bf9620dcdc05aa6802/src/emc/task/emctaskmain.cc#L814-L834)。它不等于关节已使能、所有联锁都满足或机械已经运动。

<details class="review">
<summary><strong>想一想</strong>　两个窗口都显示 AUTO，轴的瞬时速度也都是零。一个程序尚未启动，另一个正在暂停。只看模式和速度，能判断能否直接派发点动吗？</summary>

<p>不能。还要看机床状态和解释器状态。自动空闲与自动暂停在这里走不同的判断，静止本身不能替代这两个条件。</p>
</details>

### Q18　为什么要提前读程序？两级队列分别存什么？

假设从 X0 开始，使用绝对坐标、毫米和每分钟进给，允许连续运动。下面四段沿同一直线同向前进。

~~~gcode
G1 X100 F600
G1 X200 F600
G1 X300 F600
G1 X400 F600
~~~

`F600` 在这里是每分钟 600 mm。一分钟有 60 秒，所以每秒走 10 mm。第一段匀速走完约需 10 秒，下面暂时忽略加减速耗时。

如果每到一个终点才读取下一行，Motion 接近 X100 时只知道轨迹到这里结束，必须为停下留出距离。如果后续共线段提前进入运动队列，在运动模式和约束允许时，规划器就有机会保持速度穿过 X100、X200 和 X300。

~~~text
Task 预读 → 解释器与 Canonical 接口
                     ↓
       interp_list  直线、主轴、停留、换刀等内部命令
                     ↓
       执行调度      检查下一条命令何时可以派发
                     ↓ 其中的轨迹命令
Motion 轨迹队列      已提交的轨迹段及关联的同步信息
                     ↓
       轨迹规划器    根据已知路径和约束逐拍推进
~~~

**Task 预读解决“后面要做什么”，Motion 前瞻解决“怎样衔接这些运动”。** 如果后面三段还留在 Task 的队列里，Motion 就不能拿它们规划速度。预读也有限度，队列容量和需要同步的指令都可能让它暂时停下来。

Task 在[同一次主循环](https://github.com/LinuxCNC/linuxcnc/blob/56a6aefab27dc303d65173bf9620dcdc05aa6802/src/emc/task/emctaskmain.cc#L2902-L2929)里先调用 `emcTaskPlan()`，再调用 `emcTaskExecute()`。[预读逻辑](https://github.com/LinuxCNC/linuxcnc/blob/56a6aefab27dc303d65173bf9620dcdc05aa6802/src/emc/task/emctaskmain.cc#L463-L540)组织产生新命令，[执行器](https://github.com/LinuxCNC/linuxcnc/blob/56a6aefab27dc303d65173bf9620dcdc05aa6802/src/emc/task/emctaskmain.cc#L2059-L2093)从 `interp_list` 取出命令。生产者和消费者可以这样交替工作，无须各自占用一个线程。

<details class="review">
<summary><strong>想一想</strong>　解释器已经读到了 X400，Motion 的队列里却只有到 X100 的一段。此时能保证轴匀速通过 X100 吗？</summary>

<p>不能。先确认后续轨迹段有没有在需要减速之前交到 Motion，再看路径控制模式、方向变化和速度限制是否允许连续通过。读到了哪一行不能代替运动队列的内容。</p>
</details>

### Q19　G4 P3 的三秒从哪一刻开始算？

把四条直线改成一个更能暴露问题的例子。仍从 X0 开始，要求到达 X100 后原地停留 3 秒，再向 X200 移动。

~~~gcode
G1 X100 F600
G4 P3
G1 X200 F600
~~~

第一段运动约需 10 秒。如果刚提交第一段就启动计时，3 秒过去时，轴只走到约 X30。等轴抵达 X100，计时早已结束，真正需要的停留就消失了。

~~~text
时刻         0 秒           3 秒             10 秒        13 秒
第一段运动    X0 ────────── X30 ─────────── X100
过早计时      └─── 已过 3 秒 ─┘
正确计时                                    └─ 停留 3 秒 ─┘
第二段运动                                                → X200
~~~

Task 给队列中的命令规定两类等待。`before` 回答“什么时候允许发出这条命令”，`after` 回答“发出以后，还要等什么才能推进下一条”。[commandWaits() 的规则表](https://github.com/LinuxCNC/linuxcnc/blob/56a6aefab27dc303d65173bf9620dcdc05aa6802/src/emc/task/emctaskmain.cc#L1885-L1957)将两者放在一起。

| 队列命令 | 派发前要等什么 | 派发后执行器额外等什么 |
|---|---|---|
| 普通直线、圆弧 | 前面的 I/O 工作完成 | 无，可继续为 Motion 补充轨迹 |
| 主轴启动、停止 | 前面的 Motion 和 I/O 工作完成 | 此处无额外等待，到速条件见 Q16 |
| 停留 `G4` | 前面的 Motion 和 I/O 工作完成 | 到达计时截止时刻 |

执行器到达停留指令，先等 Motion 与 I/O 报告完成。接着[记录截止时刻](https://github.com/LinuxCNC/linuxcnc/blob/56a6aefab27dc303d65173bf9620dcdc05aa6802/src/emc/task/emctaskmain.cc#L1278-L1282)，进入 `WAITING_FOR_DELAY`，以后[每轮检查时间](https://github.com/LinuxCNC/linuxcnc/blob/56a6aefab27dc303d65173bf9620dcdc05aa6802/src/emc/task/emctaskmain.cc#L2377-L2389)。整个 Task 主循环仍可读取新命令、处理终止请求并更新状态。

<details class="review">
<summary><strong>想一想</strong>　真实的第一段由于加减速花了 10.6 秒。若其他前置条件都已满足，第二段最早约在第几秒可以开始？为什么不直接让 Task 睡眠 3 秒？</summary>

<p>约在第 13.6 秒。计时起点跟着前一段的实际完成时刻走，调度检查还可能带来少量延迟。让整个线程睡眠会让 Task 在这段时间内无法正常处理新命令。状态机只暂停后续工单的推进。</p>
</details>

### Q20　解释器读到了最后一行，整台机床就干完了吗？

假设执行器正在处理第 100 行的停留，解释器已读到第 150 行。只要预读条件允许，解释器可以处于 `READING`，执行器同时处于 `WAITING_FOR_DELAY`。**这两组状态各自描述一件工作进行到了哪一步。** 它们可以在同一个主循环里交替更新。

调试时，看见三个行号不一致，先看它们分别来自哪里。

| 状态字段 | 对应的进度 | 它不能证明什么 |
|---|---|---|
| [readLine](https://github.com/LinuxCNC/linuxcnc/blob/56a6aefab27dc303d65173bf9620dcdc05aa6802/src/emc/task/emctaskmain.cc#L503-L520) | 解释器读到的程序行 | 这一行已经派发 |
| [currentLine](https://github.com/LinuxCNC/linuxcnc/blob/56a6aefab27dc303d65173bf9620dcdc05aa6802/src/emc/task/emctaskmain.cc#L2067-L2077) | Task 从队列取出的命令所关联的行 | 这条命令已经满足前置条件 |
| [motionLine](https://github.com/LinuxCNC/linuxcnc/blob/56a6aefab27dc303d65173bf9620dcdc05aa6802/src/emc/task/emctask.cc#L710-L728) | Motion 上报的运动编号所对应的行，空档中可能保留上一次的值 | 刀具的实际位置或当前是否仍在运动 |

一行程序可能产生多条内部命令，停留等命令又没有独立的运动轨迹段。三个行号不能简单相减来计算还有多少条运动，更不能把它们当成编码器读数。

**再看一个容易误判的瞬间。** 解释器已经读到文件末尾，任务队列为空，执行器也显示 `DONE`，最后一段直线却还在 Motion 中运行。执行器手头没有待派发的工作了，运动层仍有工作。此时整体状态仍应是执行中。

在[程序末尾的等待逻辑](https://github.com/LinuxCNC/linuxcnc/blob/56a6aefab27dc303d65173bf9620dcdc05aa6802/src/emc/task/emctaskmain.cc#L675-L701)和[整体完成判断](https://github.com/LinuxCNC/linuxcnc/blob/56a6aefab27dc303d65173bf9620dcdc05aa6802/src/emc/task/emctaskmain.cc#L3078-L3098)中，可以看到 Task 还要逐项核对以下条件。

- 计划和执行没有报错，解释器已经空闲，执行器处于 `DONE`。
- MDI 队列与 `interp_list` 都为空，手上也没有刚取出、还没派发的命令。
- Motion 与 I/O 都报告完成。

<details class="review">
<summary><strong>想一想</strong>　所有队列都空了，Motion 和 I/O 也已完成。执行器手里却还有一条已取出、尚未派发的命令。只判断队列长度，会漏掉什么？</summary>

<p>会漏掉已经离开队列、仍由执行器持有的工作。源码还检查 <code>emcTaskCommand == NULL</code>，并联合判断各层状态。判断一批工单是否完成，既要看有没有待取的，也要看有没有拿在手上和已经交给下游的。</p>
</details>

**第四章回看　两条路径怎样汇合**

~~~text
UI / 控制程序 ── NML ──→ Task 收命令、判断状态和模式
                                 │
                 ┌───────────────┴───────────────┐
            允许直接处理的请求                 自动加工
              例如手动点动               预读 → 解释 → 标准动作
                 │                              ↓
                 │                         interp_list
                 │                              ↓
                 │                       执行器检查等待条件
                 └───────────────┬───────────────┘
                          emcTaskIssueCommand
                                 │
                    按命令类型交给相应的处理逻辑
                    运动接口 / 辅助 I/O / 本地计时
                                 ↓
                   Task 汇总状态，经 NML 返回前端
~~~

回到第一章的点动按钮。一次普通点动可以经[直接命令路径](https://github.com/LinuxCNC/linuxcnc/blob/56a6aefab27dc303d65173bf9620dcdc05aa6802/src/emc/task/emctaskmain.cc#L1007-L1048)到达运动接口。自动加工则需要预读、解释和排队。两条路径都由 Task 组织，Motion 负责实时运动。**Task 决定这份工作能不能交、什么时候交、怎样判断交出去的工作已经完成。**

---

## 第五章　G 代码解释器与标准加工接口

**如果只把一行 `G1 X100 F600` 交给 Motion，它能知道刀具该去哪里吗？** 从这行代码出发，先找出藏在前文里的信息，再跟踪它如何变成第四章所说的“工单”。

本章的直线示例采用毫米、每分钟进给，假设工件坐标系与机床坐标系重合，不考虑刀具补偿和坐标旋转。

### Q21　同一行代码，为什么能得到两个终点？

两次都从 X40 mm 出发。只改第一行，看看第二行里的 `100` 指什么。

| | 程序 A | 程序 B |
|---|---|---|
| 第一行 | `G90` 绝对坐标 | `G91` 增量坐标 |
| 第二行 | `G1 X100 F600` | `G1 X100 F600` |
| X100 的意思 | 走到 X100 mm | 从当前程序位置沿 X 正向走 100 mm |
| 终点 | 100 mm | 40 mm + 100 mm = 140 mm |
| 实际要求的位移 | 60 mm | 100 mm |

`G1` 说明采用直线进给，`F600` 在这里表示每分钟进给 600 mm，折合每秒 10 mm。终点不同，编程进给速度相同。

解释器把当前行与先前建立的编程状态合在一起，确定这次运动的含义。传到后面的直线运动命令已经有明确的终点，轨迹规划器无需从文件开头重读程序来寻找最近一次 `G90` 或 `G91`。

源码对照：[计算程序终点 find_ends](https://github.com/LinuxCNC/linuxcnc/blob/56a6aefab27dc303d65173bf9620dcdc05aa6802/src/emc/rs274ngc/interp_find.cc#L159) · [解释直线运动 convert_straight](https://github.com/LinuxCNC/linuxcnc/blob/56a6aefab27dc303d65173bf9620dcdc05aa6802/src/emc/rs274ngc/interp_convert.cc#L5629)

<details class="review">
<summary><strong>想一想</strong>　仍从 X40 mm 出发。如果想让增量程序也走到 X100 mm，第二行的 X 应该写多少？两份程序能否交出相同的运动目标？</summary>

<p>写 <code>G1 X60 F600</code>。从 40 mm 再走 60 mm，终点正好是 100 mm。在其他条件相同的情况下，两份程序可以得到相同的直线进给目标。区别留在解释器的编程状态里，下一行仍可能产生不同结果。</p>
</details>

### Q22　只有 X20 的一行，凭什么知道怎么走、走多快？

从 X40 mm 开始，按行读下面的程序。试着用手遮住表格的最后两列，每读一行就自己报出一个终点。

| 程序行 | 这一行改变了什么 | 解释后的 X 位置 | 编程进给 |
|---|---|---:|---:|
| `G91` | 后续距离按增量解释 | 40 mm | 本行不运动 |
| `G1 X10 F600` | 选直线进给，设置进给速度 | 40 + 10 = 50 mm | 600 mm/min |
| `X20` | 只给出本次增量 | 50 + 20 = 70 mm | 600 mm/min |
| `X30` | 只给出本次增量 | 70 + 30 = 100 mm | 600 mm/min |
| `X-10` | 这次向负方向走 | 100 − 10 = 90 mm | 600 mm/min |

**模态**指某种设定在后续程序行继续有效，直到被同组的新设定等改变。最后一行继承了增量方式、直线运动和进给速度，却给出了新的负向位移。编程进给保持不变，实际速度仍须随换向而变化。

在 [Interp 类](https://github.com/LinuxCNC/linuxcnc/blob/56a6aefab27dc303d65173bf9620dcdc05aa6802/src/emc/rs274ngc/rs274ngc_interp.hh#L747)中，`_setup` 保存解释器上下文。看 [setup 的成员](https://github.com/LinuxCNC/linuxcnc/blob/56a6aefab27dc303d65173bf9620dcdc05aa6802/src/emc/rs274ngc/interp_internal.hh#L757-L794)就能找到这几项分工。

| 字段 | 解释下一行时要回答的问题 | 执行到表末的含义 |
|---|---|---|
| `distance_mode` | X 数字表示终点还是增量？ | 增量，G91 |
| `motion_mode` | 这一行省略运动方式时沿用什么？ | 直线进给，G1 |
| `feed_mode`、`feed_rate` | F 按什么单位解释？数值是多少？ | G94，每分钟 600 mm |
| `current_x` | 下一次增量从哪个程序坐标起算？ | 90 mm |

<details class="review">
<summary><strong>想一想</strong>　在表末追加一行 G90，再写一行 X20，没有重写 G1 和 F。终点是 20 mm 还是 110 mm？速度设定还在吗？</summary>

<p>终点为 20 mm。G90 改变了距离的解释方式，直线进给和每分钟 600 mm 的设定仍在。不同模态组可以分别改变，切换其中一项不会清空全部上下文。</p>
</details>

### Q23　程序位置已经是 X400，电机才走到 X125，差了 275 mm 吗？

从 X0 开始，解释器连续读完四次正向 100 mm 的增量运动。它记录的程序位置依次是 100、200、300、400 mm。即使机械还没启动，第五次再写 `X100`，解释器也应该得到 X500 mm。否则，读程序的速度竟会改变工件的尺寸。

假设稍后截取了下面三个值。为方便比较，取单轴直接映射，三者方向、单位和零点一致。

| 读到的值 | 谁维护它 | 这份数据回答什么 |
|---|---|---|
| 400.000 mm | 解释器的程序位置 | 已经解释到哪里？ |
| 125.000 mm | Motion 保存的关节给定 | 这次检查所依据的指令是什么？ |
| 124.980 mm | Motion 读到的关节反馈 | 反馈系统报告到了哪里？ |

本例的关节跟随误差为 **125.000 mm − 124.980 mm = 0.020 mm**，即 20 μm。这里 mm 是毫米，μm 是微米，1 mm 等于 1000 μm。程序位置领先给定的 275 mm 属于预读与执行的进度差，不能拿来判断伺服落后了多少。

[普通直线的解释过程](https://github.com/LinuxCNC/linuxcnc/blob/56a6aefab27dc303d65173bf9620dcdc05aa6802/src/emc/rs274ngc/interp_convert.cc#L5767-L5774)会更新解释器自己的程序坐标。程序中止、探测等需要重新确认位置的场景另有同步过程，不能把普通增量指令的计算方式套到所有情况。

<details class="review">
<summary><strong>想一想</strong>　四次 X100 在电机起步前就解释完了。若每次都把当时为零的编码器位置当成起点，四条命令会得到哪四个终点？加工结果会依赖什么？</summary>

<p>四个终点都会是 X100 mm。若预读慢一些，反馈已经变化，同一份程序又会算出别的终点。程序几何会意外依赖预读速度和机械响应，所以连续增量运动必须从上一个程序终点接着算。</p>
</details>

### Q24　为什么要在解释器和任务队列之间增加 Canonical 接口？

假如解释器遇到直线就直接向真实加工队列塞入命令，开发一个只画图的预览器时，还得想办法把这段代码与机床执行环境分开。LinuxCNC 给两边约定了一组标准加工动作，例如 `STRAIGHT_FEED` 表示直线进给，`ARC_FEED` 表示圆弧进给，`DWELL` 表示停留。

沿着同名的 `STRAIGHT_FEED` 去找，会看到三个实现。它们分别供不同程序使用。

| 使用场景 | 谁接手这个动作 | 接下来发生什么 |
|---|---|---|
| 机床加工 | [emccanon.cc](https://github.com/LinuxCNC/linuxcnc/blob/56a6aefab27dc303d65173bf9620dcdc05aa6802/src/emc/task/emccanon.cc#L1706-L1715) | 换算单位、处理坐标变换，把终点交给轨迹段处理逻辑 |
| 轨迹预览 | [gcodemodule.cc](https://github.com/LinuxCNC/linuxcnc/blob/56a6aefab27dc303d65173bf9620dcdc05aa6802/src/emc/rs274ngc/gcodemodule.cc#L514-L521) | 记录位置，把直线数据传给预览端的处理对象 |
| 独立解释与调试 | [saicanon.cc](https://github.com/LinuxCNC/linuxcnc/blob/56a6aefab27dc303d65173bf9620dcdc05aa6802/src/emc/sai/saicanon.cc#L428-L446) | 输出动作信息，便于核对解释结果 |

**同一句“沿直线进给到这里”，可以用于加工，也可以用于画图。** 解释器负责读懂这句话，接口约定动作的含义和参数，接收方决定如何使用它。三条路径可分别使用，无须在加工时同时运行三个实现。

<details class="review">
<summary><strong>想一想</strong>　现在只想统计二维直线进给总长。每次收到终点，还需要保存什么，才能算出这一段的长度？快速定位是否也要关心？</summary>

<p>需要保存上一段结束时的位置，作为这一段的起点。快速定位即使不计入进给总长，也会改变下次进给的起点。统计器应更新位置，并保证两点使用一致的坐标系和单位。它无须自己再解析 G90 和 G91。</p>
</details>

### Q25　换一种加工语言，哪些部分可以复用？

设想自己设计了一种加工语言。下面两列采用同一套坐标、单位和进给约定，右列只是说明语义的伪代码。

| G 代码 | 自定义语言 |
|---|---|
| `G90` | `Absolute()` |
| `G1 X100 Y200 F600` | `MoveLinear(100, 200, 600)` |
| `G4 P3` | `Delay(3)` |
| `G1 X0 Y0 F600` | `MoveLinear(0, 0, 600)` |

如果新解释器能提供同等语义的标准动作，就可以复用后面的加工动作处理逻辑，Motion 无需理解新语言的拼写。完整接入还要处理程序生命周期、状态同步、单位、错误和行号等约定。反过来，更换硬件驱动时，只要对上的接口约定保持一致，解释器也无需学习新的设备协议。

**从一行程序到一份工单**，按这个顺序读源码。

~~~text
Task 组织预读                 现在能否继续读下一行？
        ↓
Interp + _setup              这行在当前模态下表示什么？
        ↓
Canonical 标准动作            例如 STRAIGHT_FEED，直线进给
        ↓
emccanon.cc                  转换坐标、处理轨迹段、生成内部命令
        ↓
interp_list                  保存待调度的命令及关联行号
        ↓
emcTaskExecute               检查队列容量、前置条件与等待状态
        ↓
emcTaskIssueCommand          按类型派发，直线命令交给运动接口
        ↓
Motion                       接收轨迹段，按实时节拍推进
~~~

这里有个容易误读的细节。[接收一个直线终点](https://github.com/LinuxCNC/linuxcnc/blob/56a6aefab27dc303d65173bf9620dcdc05aa6802/src/emc/task/emccanon.cc#L1492-L1518)和[生成内部直线命令](https://github.com/LinuxCNC/linuxcnc/blob/56a6aefab27dc303d65173bf9620dcdc05aa6802/src/emc/task/emccanon.cc#L1406-L1439)是不同步骤。实现可以暂存和处理相邻线段，不能假定每一行 G 代码都立刻对应一条队列消息。真正取到直线命令后，再看 [Task 如何派发](https://github.com/LinuxCNC/linuxcnc/blob/56a6aefab27dc303d65173bf9620dcdc05aa6802/src/emc/task/emctaskmain.cc#L1247-L1257)。

<details class="review">
<summary><strong>想一想</strong>　换了加工语言，轨迹预览和实际加工都把增量当成了绝对坐标。两条路径共同依赖什么？第一处该核对哪里？</summary>

<p>先核对新解释器保存的距离模式、程序起点，以及交给标准加工接口的终点和单位。如果在两条路径分开之前，终点就已经算错，改运动控制器或伺服参数都不会纠正这段程序的几何含义。</p>
</details>

## 第六章　Motion、轨迹规划与运动学

**Task 已经把终点交给 Motion，接下来每隔 1 ms，谁算出电机这一拍应该去哪里？** 这一章沿普通笛卡尔协调运动路径阅读源码。点动、回零、关节空间运动还有各自的处理分支。

### Q26　一条命令执行 10 秒，为什么有两个实时函数？

假设匀速走 100 mm，速度为 10 mm/s，暂时忽略起停时间。运动需要 10 秒。伺服周期取 1 ms，每秒有 1000 拍，10 秒就有 **10000 拍**。

| 实时函数 | 这一拍负责什么 | 例子中调用多少次 |
|---|---|---|
| `motion-command-handler` | 检查是否有新运动命令，按类型更新队列或状态 | 约 10000 次检查，这条新直线只处理一次 |
| `motion-controller` | 读反馈、检查状态、推算并输出这一拍的给定 | 约 10000 次周期更新 |

看[示例 HAL 配置](https://github.com/LinuxCNC/linuxcnc/blob/56a6aefab27dc303d65173bf9620dcdc05aa6802/configs/sim/axis/axis_mm_scurve.hal#L5-L6)，它们依次排在同一个 `servo-thread` 中。命令处理器通过[比较序号](https://github.com/LinuxCNC/linuxcnc/blob/56a6aefab27dc303d65173bf9620dcdc05aa6802/src/emc/motion/command.c#L500-L521)识别新命令。即使第 5000 拍什么新命令都没有，控制器仍要根据已有轨迹继续计算。

**如果第 5000 拍恰好收到普通程序终止请求呢？**

1. [命令处理器识别 EMCMOT_ABORT](https://github.com/LinuxCNC/linuxcnc/blob/56a6aefab27dc303d65173bf9620dcdc05aa6802/src/emc/motion/command.c#L604-L639)，在本例的协调运动分支调用 `tpAbort()`。
2. [tpAbort()](https://github.com/LinuxCNC/linuxcnc/blob/56a6aefab27dc303d65173bf9620dcdc05aa6802/src/emc/tp/tp.c#L4757-L4770) 发出暂停请求，记录正在终止的状态，随后返回。
3. 后续周期由控制器继续推进轨迹规划。[规划器检查终止进度](https://github.com/LinuxCNC/linuxcnc/blob/56a6aefab27dc303d65173bf9620dcdc05aa6802/src/emc/tp/tp.c#L4637-L4644)，在满足停止条件时处理收尾。

接收终止请求和完成减速发生在不同时间。这里讨论普通程序终止，急停与安全转矩关闭（STO）需要单独分析。

<details class="review">
<summary><strong>想一想</strong>　若命令处理器收到终止请求后就在原地等速度降到零，同一线程里的哪个函数会一直轮不到执行？</summary>

<p>后面的 motion-controller 无法运行。它原本要继续读取反馈、推进减速并更新给定。把终止要求记为状态再返回，才能让后续各拍继续完成停车过程。</p>
</details>

### Q27　规划器如何把一条直线变成随时间变化的位置？

从 (0, 0) 走到 (30, 40)，坐标单位为 mm。要求沿路径以最高 100 mm/s 进给，加减速度大小均取 200 mm/s²。先把“沿哪条路走”和“这一刻走了多远”分开。

**第一步，确定路径。** 两条直角边长 30 mm 和 40 mm，用勾股定理求出斜边。

`L = √(ΔX² + ΔY²) = √(30² + 40²) mm = 50 mm`

- `L` 是路径总长，`X`、`Y` 是两个坐标，单位都是 mm。`Δ` 读作“变化量”，`ΔX` 和 `ΔY` 分别是终点减起点，得到 30 mm 和 40 mm。
- `²` 表示自己乘自己，平方后单位是 mm²。`√` 表示开平方，30 的平方加 40 的平方得到 2500，开平方得到 50，单位回到 mm。

**第二步，把走过的距离分给两个轴。** 本例从零点出发，沿直线每走 1 mm，X 前进 0.6 mm，Y 前进 0.8 mm。

`X = 0.6 × s`，`Y = 0.8 × s`

- `s` 是从起点沿路径已走的距离，单位 mm。`X`、`Y` 是对应的目标坐标，单位 mm。`×` 表示相乘。
- 0.6 来自 30 除以 50，0.8 来自 40 除以 50，都是不带单位的方向比例。例如 `s` 为 20 mm 时，X 为 12 mm，Y 为 16 mm。

| 沿路径走了多少 | X 目标 | Y 目标 |
|---:|---:|---:|
| 0 mm | 0 mm | 0 mm |
| 10 mm | 6 mm | 8 mm |
| 25 mm | 15 mm | 20 mm |
| 50 mm | 30 mm | 40 mm |

**第三步，安排时间。** 如果能维持 100 mm/s 的合成速度，两个轴的速度分别为 60 和 80 mm/s。1 ms 等于 0.001 s，这一毫秒内两轴分别增加 0.06 和 0.08 mm。这里的 `s` 放在单位 mm/s 里表示秒，与上面单独表示路径距离的变量含义不同。

但这条线够长吗？假设从静止起步，终点也要停住，加减速期间加速度大小恒定，不限制加加速度。每秒能把速度提高 200 mm/s，加到 100 mm/s 需要 0.5 秒。速度均匀上升，平均速度为 50 mm/s，半秒就走了 25 mm。

| 阶段 | 耗时 | 路程 | 阶段结束时的速度 |
|---|---:|---:|---:|
| 加速 | 0.5 s | 25 mm | 100 mm/s |
| 匀速 | 0 s | 0 mm | 100 mm/s |
| 减速 | 0.5 s | 25 mm | 0 mm/s |

结果很巧，**走到中点刚好达到最高速度，立刻就得减速**。前面算的每毫秒增量描述假设的匀速段，不能把它逐拍套到这条完整的起停轨迹上。

源码对照：[加入直线轨迹段 tpAddLine](https://github.com/LinuxCNC/linuxcnc/blob/56a6aefab27dc303d65173bf9620dcdc05aa6802/src/emc/tp/tp.c#L2234-L2296) · [推进规划周期 tpRunCycle](https://github.com/LinuxCNC/linuxcnc/blob/56a6aefab27dc303d65173bf9620dcdc05aa6802/src/emc/tp/tp.c#L4599-L4644)

<details class="review">
<summary><strong>想一想</strong>　起点不变，终点改成 (60, 80) mm，速度与加速度限制不变。两轴的方向比例会变吗？这次能匀速走多久？</summary>

<p>路径长度翻倍到 100 mm，方向比例仍为 0.6 和 0.8。加速和减速各用 25 mm，中间余下 50 mm。按每秒 100 mm 计算，可以匀速走 0.5 秒。</p>
</details>

### Q28　第二段还没走，怎么就改变了第一段的速度？

从 A 点 (0, 0) 沿 X 正方向走到 B 点 (100, 0)，最高速度取 100 mm/s。两段程序的第一行相同，第二行却不同。

~~~text
程序 A　允许连续通过                 程序 B　严格沿直角边走，不许圆滑过渡
                                                C (100, 100)
                                                ↑
                                                │
A ───────── B ───────── C          A ─────────── B
0          100         200         0            100
~~~

程序 A 在 B 点前后的方向一致，其他约束允许时可以匀速通过。程序 B 若以非零速度直接过角，X 速度必须瞬间归零，Y 速度还得瞬间建立。有限加速度下，严格沿两条直线走就需要在 B 点停到零速再换向。

**什么时候必须开始减速？** 沿用恒定减速度、最终速度为零的理想模型。

`d = v² ÷ (2 × a)`

- `d` 是刹停需要的距离，单位 mm。`v` 是开始制动时的速度，单位 mm/s。`a` 取减速度的正数大小，单位 mm/s²，表示每秒速度能降低多少。
- `²` 表示平方，`÷` 表示相除，`×` 表示相乘，括号表示先算里面。2 是无单位的常数，来自匀减速到零时平均速度为初速度的一半。
- 代入 `v` 为 100 mm/s、`a` 为 200 mm/s²，得到 `100² ÷ (2 × 200) = 25 mm`。也可以心算，降到零需要 0.5 秒，平均每秒走 50 mm，半秒正好 25 mm。

所以程序 B 中，最迟从 **X75 mm** 就要开始减速。若增加加加速度限制或其他约束，实际规划可能需要更早开始。

[tpRunOptimization()](https://github.com/LinuxCNC/linuxcnc/blob/56a6aefab27dc303d65173bf9620dcdc05aa6802/src/emc/tp/tp.c#L1808-L1852) 中有一段很适合读的源码注释。规划器从队列后部往前看，根据后段能够接受的速度，推算前段出口速度的上限。**Task 预读让后续动作提前可用，TP 前瞻让未来的路径影响眼下的速度。**

<details class="review">
<summary><strong>想一想</strong>　把到 B 点前的直线切成许多条 1 mm 的小线段。要以 100 mm/s 接近这个直角，只看到下一条线段够吗？</summary>

<p>不够。理想制动距离就有 25 mm，约覆盖 25 条这样的小线段。这个数字帮助理解所需的路径长度，不能直接当成某个前瞻参数的推荐值。若可用路径太短，规划器可能需要更早限速。</p>
</details>

### Q29　只有 X、Y 两个坐标，为什么能有三个关节？

对普通 XY 平台和双驱龙门发出同样的增量指令 `G91 G1 X10 Y20 F600`。假设龙门已经校正，两侧正方向一致，关节位移均已换算成毫米。

| 机构 | 空间位移 | Joint 0 | Joint 1 | Joint 2 |
|---|---|---:|---:|---:|
| 普通 XY 平台 | X 增加 10，Y 增加 20 | 10 mm | 20 mm | 无 |
| 双驱龙门 XYY | X 增加 10，Y 增加 20 | 10 mm | 20 mm | 20 mm |

**Axis 表达空间坐标，Joint 表达机构关节。** 龙门两侧共同实现同一个 Y 位移，所以每侧都走 20 mm。若两侧各走 10 mm，横梁也只前进了 10 mm。

~~~text
指令方向    空间目标 (X, Y)  →  逆运动学 IK  →  关节目标 (J0, J1, J2)
反馈方向    空间反馈 (X, Y)  ←  正运动学 FK  ←  关节反馈 (J0, J1, J2)
~~~

- **逆运动学**回答“末端要去这里，每个关节各去哪里”。在本例中，X 交给关节 0，Y 同时交给关节 1 和 2。
- **正运动学**回答“已知关节的位置，按机构模型推算，末端在哪里”。计算出的一个空间 Y 值无法完整描述龙门两侧是否平齐，仍要保留关节反馈。

[trivkins](https://github.com/LinuxCNC/linuxcnc/blob/56a6aefab27dc303d65173bf9620dcdc05aa6802/src/emc/kinematics/trivkins.c#L21-L33) 支持简单映射和重复坐标。换成机械臂时，空间直线仍可用相同方式描述，关节的运动可能相当复杂。运动学模块把这种差异集中起来。机构的工作范围和关节速度等约束仍会影响路径是否可行、实际能跑多快。

<details class="review">
<summary><strong>想一想</strong>　龙门两边的目标都是 20 mm，左边反馈 20 mm，右边只有 19 mm。如果界面只显示一个 Y 坐标，能证明横梁没有歪斜吗？</summary>

<p>不能。两侧反馈差了 1 mm，一个 Y 数字无法同时表达两侧各自的位置和偏差。还要分别比较关节给定和反馈，并结合两侧的机械基准判断。这里也说明了为什么要在关节层保留独立监督。</p>
</details>

### Q30　一个伺服周期内，Motion 先检查旧给定，还是先算新给定？

**先算中间的三个点。** 假设轨迹点间隔 4 ms，伺服周期与 EtherCAT PDO 周期均为 1 ms。取已经进入稳定匀速的一小段，使用上题的 XYY 直接映射，忽略补偿和固定时延。表中的时间沿轨迹标注，用来说明点间关系，不代表具体设备的收发时间戳。

| 时刻 | X 目标 | Y 目标 | 关节 0 / 1 / 2 的给定（mm） | 这一点怎么来 |
|---:|---:|---:|---|---|
| 0 ms | 0.00 mm | 0.00 mm | 0.00 / 0.00 / 0.00 | 已知轨迹点 |
| 1 ms | 0.06 mm | 0.08 mm | 0.06 / 0.08 / 0.08 | 中间点 |
| 2 ms | 0.12 mm | 0.16 mm | 0.12 / 0.16 / 0.16 | 中间点 |
| 3 ms | 0.18 mm | 0.24 mm | 0.18 / 0.24 / 0.24 | 中间点 |
| 4 ms | 0.24 mm | 0.32 mm | 0.24 / 0.32 / 0.32 | 已知轨迹点 |
| 8 ms | 0.48 mm | 0.64 mm | 0.48 / 0.64 / 0.64 | 下一已知轨迹点 |

4 ms 中有 4 个 1 ms 间隔。X 总共增加 0.24 mm，每拍增加 0.06 mm。Y 总共增加 0.32 mm，每拍增加 0.08 mm。所以第 2 ms 的两个 Y 关节都应得到 0.16 mm。

这里需要的功能叫**插补**，它根据轨迹点计算中间时刻的给定。滤波关心信号中哪些变化要保留、哪些要衰减。匀速直线可以手算等分，实际源码采用三次插补，遇到加减速时不能照搬等分法。

**再顺着一拍的调用顺序读源码。** 先运行前面讲过的命令处理器，再进入 [emcmotController 主循环](https://github.com/LinuxCNC/linuxcnc/blob/56a6aefab27dc303d65173bf9620dcdc05aa6802/src/emc/motion/control.c#L254-L288)。下面只保留正常协调运动的主要步骤。

~~~text
本拍开始
  │
  ├─ process_inputs       读 HAL 反馈，换算关节位置，计算跟随误差
  ├─ do_forward_kins      按机构模型更新空间反馈
  ├─ check_for_faults     检查跟随误差标志、限位、驱动器故障等
  ├─ set_operating_mode   处理运动模式
  │
  ├─ get_pos_cmds         生成本拍给定
  │    ├─ 关节插补器需要新轨迹点时
  │    │    ├─ tpRunCycle          推进轨迹规划
  │    │    ├─ kinematicsInverse   将空间目标转换为关节目标
  │    │    └─ cubicAddPoint       把关节点加入各自的插补器
  │    └─ cubicInterpolate         计算本拍关节位置、速度等
  │
  ├─ compute_screw_comp   计算丝杠与反向间隙等补偿
  ├─ output_to_hal        输出电机位置给定及相关信号
  └─ update_status        更新运动状态
~~~

这里有两处顺序值得记住。第一，**反馈进入系统时走正运动学，空间目标下发时走逆运动学**。第二，控制器每拍更新关节给定，只有插补器需要新点时才向规划器取点。HAL 引脚更新后，还要由配置的设备组件完成实际总线交换。

源码对照：[何时取新轨迹点](https://github.com/LinuxCNC/linuxcnc/blob/56a6aefab27dc303d65173bf9620dcdc05aa6802/src/emc/motion/control.c#L1696-L1704) · [逆运动学和关节插补](https://github.com/LinuxCNC/linuxcnc/blob/56a6aefab27dc303d65173bf9620dcdc05aa6802/src/emc/motion/control.c#L1777-L1824) · [输出到 HAL](https://github.com/LinuxCNC/linuxcnc/blob/56a6aefab27dc303d65173bf9620dcdc05aa6802/src/emc/motion/control.c#L2474-L2487)

**伺服驱动器已经闭环，LinuxCNC 为什么还要看反馈？**

在 EtherCAT CSP 模式下，驱动器通过内部控制环跟随给定。LinuxCNC 还要监督各关节能否按整机的要求协调运动。例如龙门右侧落后，驱动器尚未报警时，整机允许的误差可能已经超限。两者使用的给定来源、采样时刻和误差门槛也可能不同。

[正常关节的输入处理](https://github.com/LinuxCNC/linuxcnc/blob/56a6aefab27dc303d65173bf9620dcdc05aa6802/src/emc/motion/control.c#L546-L590)用这一行计算误差。

~~~cpp
joint->ferror = joint->pos_cmd - joint->pos_fb;
~~~

- `joint` 指正在检查的关节，`->` 表示访问该关节的字段。`=` 把右侧结果保存到左侧，`-` 表示减法。
- `pos_cmd` 是此刻保留的关节给定，正常连续运动时通常来自上一拍。`pos_fb` 是本拍从 HAL 读取并扣除相关补偿与偏置后的关节反馈。`ferror` 是有正负号的跟随误差。这三个量在本例中都用 mm。
- 例如已有给定为 20.00 mm，反馈为 19.97 mm，则误差为 0.03 mm。若反馈为 20.03 mm，误差就为 −0.03 mm。检查是否超限时，两者的误差大小都是 0.03 mm。

输入处理先计算误差并设置标志，随后[故障检查](https://github.com/LinuxCNC/linuxcnc/blob/56a6aefab27dc303d65173bf9620dcdc05aa6802/src/emc/motion/control.c#L954-L965)处理超限情况。此时 `get_pos_cmds()` 还没有为本拍生成新给定。即使调试界面同时显示了新给定和反馈，直接相减也可能与该拍记录的 `ferror` 不同。实际采样延迟还取决于 HAL 函数顺序、总线和驱动器，不能仅凭这段代码断言延迟恰好是一个 PDO 周期。

#### 续学练习　为什么 LinuxCNC 报了跟随误差，驱动器却没报？

假设普通直线关节已使能，处于正常协调运动，反馈有效。为了单独理解阈值差异，假设两边对同一位置误差进行判断，不引入额外延时或报警条件。下列数值仅用于推演。

| 本拍开始时已知的信息 | 数值 |
|---|---:|
| 保留的关节给定 | 100.00 mm |
| 本拍读到的关节反馈 | 99.92 mm |
| 若运动正常推进，下一步原计划生成的给定 | 100.10 mm |
| LinuxCNC 本拍允许的跟随误差 | 0.05 mm |
| 本例假设的驱动器报警阈值 | 1.00 mm |

1. 这一拍检查的跟随误差是 0.08 mm 还是 0.18 mm？
2. LinuxCNC 会触发关节跟随误差报警吗？
3. 驱动器自身达到题设的报警阈值了吗？
4. 为什么有了伺服三环，控制主机仍然需要逐拍读反馈？
5. 回到 Q4 的仿真回接。真实轴没动，只把给定当反馈，能靠这一路发现机械没有跟上吗？

<details class="review">
<summary><strong>想一想</strong>　先按主循环顺序回答五问，再展开核对。若只有 LinuxCNC 报警，能据此断定驱动器损坏吗？</summary>

<p><strong>1．检查的是 0.08 mm。</strong> 用 100.00 mm 减去 99.92 mm。本拍检查时，100.10 mm 还没有生成。若触发故障，这个预期给定甚至可能不会按原计划输出。</p>
<p><strong>2．LinuxCNC 超限。</strong> 0.08 mm 大于本拍允许的 0.05 mm，按题设会触发关节跟随误差报警。</p>
<p><strong>3．驱动器未达到题设阈值。</strong> 0.08 mm 小于 1.00 mm。真实设备还要核对驱动器内部的位置需求、单位与检测时刻，仅靠主站一条报警不能断定驱动器损坏。</p>
<p><strong>4．整机有自己的协调要求。</strong> 主机要逐关节检查运动能否跟上，尤其要识别联动轴中某一侧落后的情况。驱动器没有报警，无法证明整机满足轨迹精度要求。</p>
<p><strong>5．这一路看不出来。</strong> 仿真回接让给定充当反馈，误差可能接近零，即使真实轴根本没有动。核查实机时要沿 <code>motor-pos-fb</code> 找到信号的实际写入者，并核对缩放、方向和采样时序。</p>
</details>

---

**阅读进度　29 / 40，Q30 追问待答。** 下次先从上面的 100.00 mm 与 99.92 mm 开始，沿一拍的执行顺序说出答案。完成后进入第七章「HAL 与 RTAPI」，最后一章再串联硬件驱动和完整运行链路。

相关笔记　[LinuxCNC 配置文件](../computer/Motion/R01.md) · [用户控制接口](../computer/Motion/R02.md) · [从 EtherCAT 到伺服运动控制](./explorations/ethercat-servo-control.md)
