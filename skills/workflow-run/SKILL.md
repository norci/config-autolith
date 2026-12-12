---
name: workflow-run
description: 开发时：spec 状态机驱动。
---

## 主线边界

确认 spec 前，主线只做三件事：`git status`、建 `.agent-workflow/<slug>/`、向用户提问。输入只有用户消息、`spec.md`、既有 epic/PRD/architecture 与 `plan.md`。

确认 spec 前不做：打开项目源码、依赖源码或测试文件；在仓库里检索实现；运行导入、探针与测试。

spec 确认后，只读 spec、architecture、plan、子代理回报与 review 结论；源码与测试由子代理读。派活给路径与判据，不贴 diff。
取证类任务（复现失败、定位根因、摸清外部服务真实形状）交给 child agent 做；主线不自己跑探针、不自己读源码找根因。

用户中途提出改范围、验收判据、测试策略或架构时，主线只做路由：不读源码/测试，不做设计。把请求交给 architect，更新 architecture、plan、test-plan 与受影响 brief，重跑架构门禁后再派 dev。纯文案、注释、行号偏移可直接做，但要写 log。

dev 报告需要 brief 之外的默认值、回退分支、数据转换、公共接口或数据结构时，主线把缺口交回 architect 更新 architecture 与受影响 brief，重跑架构门禁后再派 dev；spec 层面的缺口先问用户补 spec。不让 dev 自行补全。

单任务直接做；强耦合改动，一个 dev + 一个 reviewer；不要为每个小步骤建 agent。

## 协议

- 只有主线回复用户；子代理不直接回复用户。
- peer 消息只发：任务 id、轮次、artifact 路径、要对方做什么。不回执。
- 回报主线：`PASS`、`FAIL` 或 `BLOCKED`，附 artifact；有 peer handoff 时加 `handoff=ok|fail`。
- 子代理超出能力或需要用户决定时回报 `BLOCKED: <问题>`，不猜。
- 同一任务 15 分钟无回报，发一次 nudge；再 10 分钟无回报，删掉重派或问用户。
- 每次 handoff 与轮次写进 `log.md`。
- 只等 `@parent` 回报、读 verdict 文件或 `workflow.run status`；不要没事找事代替等待。

## 工具调用

| 动作 | 调用 |
|---|---|
| 派子代理 | `child.spawn` `{name, task, context?, isolation?}` |
| dev 隔离 | `isolation: {"baseline": "<sha>", "artifactKind": "commit-range"}` |
| 追加消息（handoff/控制） | `channel.send` `{channel: "@<peer 实际名字>", text}` |
| 删除子代理 | `child.remove` `{children: ["<child>", ...]}` |
| git 命令 | `shell.run` `{command, directory}` |
| 读产物 | `resource.read` `{uri: "workspace:.agent-workflow/<slug>/..."}` |
| 波次进度 | `plan.update` `{steps}` |
| 任务图状态机 | `workflow.run` `{action, directory, slug, ...}` |
| 追加任务图 | `workflow.run` `{action: "extend", directory, slug, spec}` |

`task` 放 brief 全文，路径只作补充。

子代理可以按精确名字直接给兄弟 channel 发消息，不经主线转。规则：

- 名字用 `child.spawn` 返回的实际名字；`workflow.run` 是 `<slug>-<id>`，重试是 `<slug>-<id>-rN`，不要写死 `dev-<id>`。
- 给子代理的 task 文本里，peer 名不带 `@`（写 `slug-t1`）；子代理发送时自己加 `@`。
- handoff 只发路径与一句指令；不回执。目标已删除时回报 `@parent`。
- 结果与裁决仍回报 `@parent`：dev SHA、reviewer PASS/FAIL、gate PASS/REVISE、integrator 冲突/完成。

## spec

`workflow.run init` 的 `spec` 传 JSON 字符串或文件路径。初始任务图只有 arch 与 gate：

```json
{
  "maxParallel": 3,
  "retries": 1,
  "phases": [{"id": "arch"}, {"id": "gate"}],
  "tasks": [
    {"id": "arch", "phase": "arch", "role": "architect", "brief": "tasks/arch.md", "dependsOn": []},
    {"id": "gate", "phase": "gate", "role": "gate", "brief": "tasks/gate.md", "dependsOn": ["arch"]}
  ],
  "verify": {"reviewers": 3, "threshold": 0.66},
  "merge": {"test": "make test"}
}
```

- `phases` 按交付阶段排；`tasks[].phase` 必须存在。
- `dependsOn` 写任务 id；同 phase 内无依赖的任务并行。
- `brief` 是路径时先找 `.agent-workflow/<slug>/`，再找仓库根；否则当纯文本。brief 只写任务正文。
- `role` 默认 `dev`；`dev` 默认带隔离 worktree，其他角色不带；`isolation` 可覆盖。
- `maxParallel` 默认 3，`retries` 默认 1，`threshold` 默认 0.5；这三项在 `init` 固定，`extend` 只追加 `phases` 与 `tasks`。
- `merge.test` 写全量测试命令。
- 实施阶段的 phase 与任务在 gate PASS 后用 `extend` 追加；arch 的 brief 只写 plan，不预写实施任务图。

## 动作

1. `init`：干净仓库里建 `workflow/<slug>`，写 spec，初始化 pending 任务。参数 `directory`、`slug`、`spec`。
2. `extend`：向已 init 的 workflow 追加 `phases` 与 `tasks`。`spec` 只接受这两个键；新任务一律 pending，id 不得与已有任务重复，依赖可指向已有或新任务；合并后校验并重写 `spec.json`，已完成任务的状态与 journal 原样保留。
3. `next`：返回当前 phase 的 ready 集、running 数和 blocked；只读。
4. `status`：phase 统计、ready、running、blocked、journal；只读。
5. `spawn`：派 ready 集或 `tasks` 指定的任务。spawn 后不要轮询，等 channel 回报。
6. `complete`：收到回报后传 `task`、`result`（pass/fail）、`commit`、`note`。pass 带 `commit` 时建 `task/<id>` 分支；fail 在 `attempts <= retries` 时退回 pending。
7. `verify`：`votes` 传 JSON 数组或逗号分隔的 true/false，`threshold` 传 0..1；输出 `real <true|false>`、`votes R/T`、`threshold X`。
8. `merge`：默认按 spec 顺序合并已完成的 dev 分支，跑 `merge.test`；也可用 `branches` 指定。
9. `finish`：输出 `base..HEAD` 日志，删 task 分支，删状态目录。
10. `resume`：中断后把 `running` 退回 `pending`。

## 顺序

```text
init → next → spawn(arch) → complete(arch) → next → spawn(gate) → (REVISE: re-review) → complete(gate) → extend → next → spawn → … → verify → merge → finish
```

- `spawn` 前先 `next`；ready 为空且 blocked 非空时先处理依赖或失败任务。
- 依赖未完成的任务不能 spawn；gate 在 REVISE 轮次里保持 running，不调 `complete`。
- 同一任务重试后 `attempts` 递增，不要手工改。
- `verify` 不派评审；评审用 `spawn` 派 reviewer 任务，收齐票再调。
- `merge` 前确认要合并的任务已 `complete` 为 pass；`finish` 只在合并后调。

## 准备

1. `git status --porcelain` 有输出时先让用户提交或 stash。
2. 建 `.agent-workflow/<slug>/tasks` 与 `reviews`，把 `.agent-workflow/` 加进 `.git/info/exclude`。
3. 需求写 `spec.md`。
4. 把 `git rev-parse HEAD` 写进 `log.md` 的 `base`。

用 `workflow.run` 时不要手工建 `workflow/<slug>`；`init` 会建。

## 澄清

需求有歧义时，列出不确定点与可选项，一次问用户；用户回答连同既有 epic/PRD/architecture 是 spec 的输入。
写 `spec.md`：目标、验收判据、非目标、约束。每条验收判据带稳定编号，architecture、brief 与测试通过该编号引用。交付时每条判据可判真假。不写实现方案。
非目标逐条写：不支持的形状、不保留的兼容层、不新增的配置项与模块。spec 未写的默认值、回退分支与数据转换不实现；实现确需时回报 `BLOCKED`，先问用户补 spec。
写完自检：本轮是否打开过源码、依赖源码、测试文件，或跑过探针？是，则停手说明越界，删掉据此写下的判据，只按用户原话与既有文档重写。
用户确认 spec 后才派活。

## 架构

arch 与 gate 已在初始任务图里，不要用 `child.spawn` 派它们。

arch：`workflow.run spawn {directory, slug, tasks: "arch"}`，无 isolation。产出 `architecture.md`、`plan.md`、`tasks/<id>-brief.md`。plan.md 每行一个任务：id、波次、依赖、涉及文件、验收编号。每份 brief 含行为增量表。回报后 `complete {task: "arch", result: "pass"}`。
行为增量表表头写本任务产品码净增上限（行数与字节；无新行为时为零）。新增模块、协议或配置项在表里写它替换掉的旧实现与调用点，写不出的不建；同一语义只留一种形状。

主线核对每份 brief 的行为增量表存在、字段齐全、净增上限与替换关系可判，再进入架构门禁。

## 架构门禁

`workflow.run spawn {directory, slug, tasks: "gate"}`，role `gate`，无 isolation。brief 写运行目录、spec、architecture、plan、全部 brief 的路径与 architect 名字。结果写 `reviews/architecture.md`。

REVISE 时 gate 把 `reviews/architecture.md` 路径直接发给 architect；主线只计轮次，architect 改完回报 `@parent` 后给 gate 发 `re-review arch r<轮次>`。gate 任务保持 running，不调 `complete`。最多 2 轮。仍 REVISE 就停，把 findings 给用户。

PASS 后主线才 `complete {task: "gate", result: "pass"}`。

## 实施

gate PASS 后才用 `extend` 追加实施任务；arch 阶段不预写。`spec` 传片段 `{"phases": [...], "tasks": [...]}`：phase 按波次，dependsOn 按依赖，role `dev`，brief 指到 `tasks/<id>-brief.md`。波次大小不超过 init 的 `maxParallel`。`extend` 后 `next` 取 ready，`spawn` 派发；每个 dev 回报后 `complete`，带 SHA。

- `isolation`：`{"baseline": "<git rev-parse HEAD 的结果>", "artifactKind": "commit-range"}`。
- 任务正文 = brief 全文。

dev 回报失败时把原因写进 `log.md`，该任务不派 reviewer，问用户。

## 取证

复现失败、定位根因、摸清外部服务的真实报文形状都属取证任务，交给 child agent 做。

派取证 child：`child.spawn` 派一个取证任务，task 写目标、运行目录、已知症状、可用凭据来源、产出文件路径，并让它先读 `references/roles/forensics.md` 再动手。`child.spawn` 不前置角色模板，指路不贴模板正文。

取证 child 只读取证，不改代码：产出写 `reviews/<id>-forensics.md`，写清复现步骤与关键读数、根因（落到具体调用点与具体报文形状）、证据（报文原文与出处）、候选修法（各写代价、风险与对现有验收判据的影响）。现场实测不到的写「未确认」，不猜。

主线拿到取证结论后按结论路由：要新设计口径或新行为时交 architect 写 brief，要改代码时派 dev，要判定合规时派 reviewer。取证 child 不做这三件事。

## 评审

用 `workflow.run` 时，用 `extend` 在任务图里加 reviewer 任务：role `reviewer`，dependsOn 对应 dev 任务，brief 写运行目录、任务 id、角度、`task/<id>`、base、brief 与 architecture 路径、dev 名字。spawn 后 `complete`；票齐后 `verify`。

角度判据在 `references/roles/reviewer.md`。

reviewer 只写 `reviews/<id>-<角度>.md`，不改代码。`FAIL` 时把该文件路径直发 dev；回报 `@parent`：`PASS` 或 `FAIL <blocker 数> handoff=ok|fail`。

## 修复

有 FAIL 时 reviewer 已把 findings 路径直发 dev。主线在本任务所有 reviewer 回报后给 dev 发一次 `go <task> r<轮次>`；dev 读 `reviews/<id>-*.md` 全集再改。dev 追加 commit 后回报新 SHA，主线用新 SHA 再调 `complete` 更新 `task/<id>`。

同一批 reviewer 收到 `re-review <task> r<轮次>` 后重判自己列的 findings。每任务最多 3 轮；仍 FAIL 就停，把 findings 给用户。

`workflow.run` 的 `retries` 只处理任务级失败，不处理 review findings；findings 走 reviewer 到原 dev 的直发。

## 集成

冲突就地解决；需要设计判断时 integrator 把冲突文件直发对应 dev，并回报 `@parent` 双方分支。dev 改完回报新 SHA，主线重跑 `merge`。每波最多 3 次。

本波集成通过后 `child.remove` 删掉本波 dev 与 reviewer。

## 收尾

派 2 个 reviewer 审 `base..tip` 的全量 diff，角度同评审，另加跨任务交互与回归。role `reviewer`；brief 写运行目录、`spec.md`、`workflow/<slug>`、`base..tip`。
全量评审的 brief 另附预算与溯源：产品码行数与字节不超过基线（spec 明确新增的除外）；公开符号、配置项与测试逐条指到验收编号，非目标列出的形状、兼容层、配置与模块不得出现；指不到的按 blocker 计。

有 FAIL 时派新 dev 修（isolation，baseline 取当前 tip），把 findings 路径放进新 dev 的 brief；合并后重审。

通过后主线在 tip 上自己跑全量门禁与 `wc -l`、`wc -c`，核对预算与非目标，再把 `git log --oneline base..tip` 写进 `log.md`，回报用户分支名与提交列表。

## 角色模板

`references/roles/<role>.md`，每个角色一份。
取证角色模板是 `references/roles/forensics.md`。`workflow.run spawn` 按 `role` 自动前置；直接 `child.spawn` 不前置角色模板。主线不把会话中选中的技能视为子代理已继承的规则；子代理需要的约束写入角色模板或 brief。brief 只写任务参数，不写角色规则。

## Agent 生命周期

- 每个任务（dev、reviewer、最终 review、修复）都新开一个 child；任务结束立即 `child.remove`。不要把同一个 child 复用到另一个任务。
- 取证任务也新开 child，结论落盘后立即 `child.remove`。
- 不要重命名或改造上一个任务的 dev/reviewer 来做下一个任务；即使复用 worktree，也要新开 child 并从 baseline 读 brief。
- 三角度 reviewer 各用一个全新 child；review 轮次可由同一 reviewer 重判自己列的 findings，但不得接管另一个任务或另一个角度。
- 修复轮次优先原 dev（同一任务）；若原 dev 已跨任务或上下文已污染，新开 dev，把 findings 路径放进 brief。
- `task` 文本自包含，只写本任务 brief、路径、判据；不要把历史、上一个任务的 diff 或结论塞进新 child。
- 主线在回报缺失且 child 会话仍有上下文时，向同一 child 发一次继续指令，要求它从现有上下文继续并先落盘产物；后续按 nudge 与超时判据处理，不因单次回报缺失 `child.remove`。
- 主线在同一角度只保留一个 reviewer；verdict 路径由该 reviewer 独占，重判仍由它写回原路径。
- 停止不需要的 child 时直接 `child.remove`
