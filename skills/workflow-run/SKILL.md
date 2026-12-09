---
name: workflow-run
description: 用 workflow.run 编排交付时：spec 状态机驱动。
---

## 主线边界

确认 spec 前，主线只做三件事：`git status`、建 `.agent-workflow/<slug>/`、向用户提问。输入只有用户消息、`spec.md`、既有 epic/PRD/architecture 与 `plan.md`。

确认 spec 前不做：打开项目源码、依赖源码或测试文件；在仓库里检索实现；运行导入、探针与测试。

spec 确认后，只读 spec、architecture、plan、子代理回报与 review 结论；源码与测试由子代理读。派活给路径与判据，不贴 diff。
用户中途提出改范围、验收判据、测试策略或架构时，主线只做路由：不读源码/测试，不做设计。把请求交给 architect，更新 architecture、plan、test-plan 与受影响 brief，重跑架构门禁后再派 dev。纯文案、注释、行号偏移可直接做，但要写 log。

## 适用

多代理适合任务多、可并行、跨文件的交付。单任务直接做; 强耦合改动,一个 dev + 一个 reviewer；不要为每个小步骤建 agent。

## 协议

主线是控制面：spawn/complete/verify/merge、轮次、go 屏障、用户沟通。子代理是数据面：按名字直接 handoff，结果回报 `@parent`。

- 只有主线回复用户；子代理不直接回复用户。
- peer 消息只发：任务 id、轮次、artifact 路径、要对方做什么。不回执。
- 回报主线：`PASS`、`FAIL` 或 `BLOCKED`，附 artifact；有 peer handoff 时加 `handoff=ok|fail`。
- 子代理超出能力或需要用户决定时回报 `BLOCKED: <问题>`，不猜。
- 同一任务 15 分钟无回报，发一次 nudge；再 10 分钟无回报，删掉重派或问用户。
- 每次 handoff 与轮次写进 `log.md`。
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

`child.spawn` 没有 `model`/`effort` 字段。子代理的 model 取自父代理配置；effort 在 spawn 时取 `*task-default-reasoning-effort*`，不是父代理当前 effort。要换 effort，在 spawn 前绑定这个变量，或等子代理 idle 后用 `child.update`。spawn 后主代理自动订阅该子代理，结束时收到回报，不用轮询。`task` 放 brief 全文，路径只作补充。`workflow.run spawn` 会按 `role` 自动前置 `references/roles/<role>.md`。

`workflow.run` 由扩展提供。`child.spawn`、`child.rename/update/remove/worktree`、`job.*` 由同一个 `task-orchestrator` 注册，它只管运行时。

子代理可以按精确名字直接给兄弟 channel 发消息，不经主线转。规则：

- 名字用 `child.spawn` 返回的实际名字；`workflow.run` 是 `<slug>-<id>`，重试是 `<slug>-<id>-rN`，不要写死 `dev-<id>`。
- 给子代理的 task 文本里，peer 名不带 `@`（写 `slug-t1`），否则这段文本会作为 mention 副本投给 peer；子代理发送时自己加 `@`。
- handoff 只发路径与一句指令；不回执。目标已删除时发不出去，回退为回报 `@parent`。
- 结果与裁决仍回报 `@parent`：dev SHA、reviewer PASS/FAIL、gate PASS/REVISE、integrator 冲突/完成。

## spec

`workflow.run init` 的 `spec` 传 JSON 字符串或文件路径。最小形状：

```json
{
  "maxParallel": 3,
  "retries": 1,
  "phases": [{"id": "impl"}, {"id": "review"}],
  "tasks": [
    {"id": "t1", "phase": "impl", "role": "dev", "brief": "tasks/t1.md", "dependsOn": []},
    {"id": "t2", "phase": "review", "role": "reviewer", "brief": "tasks/t2.md", "dependsOn": ["t1"]}
  ],
  "verify": {"reviewers": 3, "threshold": 0.66},
  "merge": {"test": "make test"}
}
```

- `phases` 按交付阶段排；`tasks[].phase` 必须存在。
- `dependsOn` 写任务 id；同 phase 内无依赖的任务并行。
- `brief` 是路径时先找 `.agent-workflow/<slug>/`，再找仓库根；否则当纯文本。brief 只写任务正文；`spawn` 按 `role` 自动前置 `references/roles/<role>.md`。
- `role` 默认 `dev`；`dev` 默认带隔离 worktree，其他角色不带；`isolation` 可覆盖。
- `maxParallel` 默认 3，`retries` 默认 1，`threshold` 默认 0.5。
- `merge.test` 写全量测试命令。

## 动作

1. `init`：干净仓库里建 `workflow/<slug>`，写 spec，初始化 pending 任务。参数 `directory`、`slug`、`spec`。
2. `next`：返回当前 phase 的 ready 集、running 数和 blocked；只读。
3. `status`：phase 统计、ready、running、blocked、journal；只读。
4. `spawn`：派 ready 集或 `tasks` 指定的任务；`dev` 带隔离 worktree。spawn 后不要轮询，等 channel 回报。
5. `complete`：收到回报后传 `task`、`result`（pass/fail）、`commit`、`note`。pass 带 `commit` 时建 `task/<id>` 分支；fail 在 `attempts <= retries` 时退回 pending。
6. `verify`：`votes` 传 JSON 数组或逗号分隔的 true/false，`threshold` 传 0..1；返回 `real`、`realCount`、`total`。
7. `merge`：默认按 spec 顺序合并已完成的 dev 分支，跑 `merge.test`；也可用 `branches` 指定。
8. `finish`：输出 `base..HEAD` 日志，删 task 分支，删状态目录。
9. `resume`：中断后把 `running` 退回 `pending`。

## 顺序

```text
init → next → spawn → (等回报) → complete → next → spawn → … → verify → merge → finish
```

- `spawn` 前先 `next`；ready 为空且 blocked 非空时先处理依赖或失败任务。
- 同一任务重试后 `attempts` 递增，不要手工改。
- `verify` 不派评审；评审用 `spawn` 派 reviewer 任务，收齐票再调。
- `merge` 前确认要合并的任务已 `complete` 为 pass；`finish` 只在合并后调。
- 子代理的 model 来自父代理配置；effort 在 spawn 时取 `*task-default-reasoning-effort*`（init.lisp 当前设为 high）。

## 准备

1. `git status --porcelain` 有输出时先让用户提交或 stash。
2. 建 `.agent-workflow/<slug>/tasks` 与 `reviews`，把 `.agent-workflow/` 加进 `.git/info/exclude`。
3. 需求写 `spec.md`。
4. 把 `git rev-parse HEAD` 写进 `log.md` 的 `base`。

用 `workflow.run` 时不要手工建 `workflow/<slug>`；`init` 会建。

## 澄清

需求有歧义时，列出不确定点与可选项，一次问用户；用户回答连同既有 epic/PRD/architecture 是 spec 的输入。
写 `spec.md`：目标、验收判据、非目标、约束。每条判据在交付时能判真假。不写实现方案。
写完自检：本轮是否打开过源码、依赖源码、测试文件，或跑过探针？是，则停手说明越界，删掉据此写下的判据，只按用户原话与既有文档重写。
用户确认 spec 后才派活。

## 架构

派 architect，无 isolation：`workflow.run spawn {directory, slug, name: "architect", role: "architect", task: "<spec 路径与运行目录>"}`。角色提示词自动前置。

产出 `architecture.md`、`plan.md`、`tasks/<id>-brief.md`。plan.md 每行一个任务：id、波次、依赖、涉及文件、验收判据。
test-plan 先定最小测试矩阵：同一行为只在一个跨层用例或参数化表里证明；per-layer 复制用例视为设计缺陷，架构门禁与评审都要指出。不得用 `jscpd:ignore` 掩盖重复，重复就删或合并。

## 架构门禁

派 `gate`，role `gate`，无 isolation，任务写运行目录、spec、architecture、plan、全部 brief 的路径与 architect 名字。结果写 `reviews/architecture.md`。

REVISE 时 gate 把 `reviews/architecture.md` 路径直接发给 architect；主线只计轮次，architect 改完回报 `@parent` 后给 gate 发 `re-review arch r<轮次>`。最多 2 轮。仍 REVISE 就停，把 findings 给用户。

## 实施

用 `workflow.run` 时，把 plan.md 转成任务图 JSON：phase 按波次，dependsOn 按依赖，role `dev`，brief 指到 `tasks/<id>-brief.md`，maxParallel 取波次大小。`init` 后 `next` 取 ready，`spawn` 派发；每个 dev 回报后 `complete`，带 SHA。

- 名字用 `spawn` 返回的实际名字（`<slug>-<id>`，重试 `-r2`）。
- `isolation`：`{"baseline": "<git rev-parse HEAD 的结果>", "artifactKind": "commit-range"}`。
- 任务正文 = brief 全文；dev 提示词由 `spawn` 自动前置。

dev 回报失败时把原因写进 `log.md`，该任务不派 reviewer，问用户。

## 评审

用 `workflow.run` 时，在任务图里加 reviewer 任务：role `reviewer`，dependsOn 对应 dev 任务，brief 写运行目录、任务 id、角度、`task/<id>`、base、brief 与 architecture 路径、dev 名字。spawn 后 `complete`；票齐后 `verify`。

reviewer 提示词由 `spawn` 自动前置；角度判据在 `references/roles/reviewer.md`。

reviewer 只写 `reviews/<id>-<角度>.md`，不改代码。`FAIL` 时把该文件路径直发 dev；回报 `@parent`：`PASS` 或 `FAIL <blocker 数> handoff=ok|fail`。

## 修复

有 FAIL 时 reviewer 已把 findings 路径直发 dev。主线在本任务所有 reviewer 回报后给 dev 发一次 `go <task> r<轮次>`；dev 读 `reviews/<id>-*.md` 全集再改。dev 追加 commit 后回报新 SHA，主线用新 SHA 再调 `complete` 更新 `task/<id>`。

同一批 reviewer 收到 `re-review <task> r<轮次>` 后重判自己列的 findings。每任务最多 3 轮；仍 FAIL 就停，把 findings 给用户。

`workflow.run` 的 `retries` 只处理任务级失败，不处理 review findings；findings 走 reviewer 到原 dev 的直发。

## 集成

用 `workflow.run` 时，`merge` 按 spec 顺序合并已完成的 dev 分支，跑 `merge.test`。

冲突就地解决；需要设计判断时 integrator 把冲突文件直发对应 dev，并回报 `@parent` 双方分支。dev 改完回报新 SHA，主线重跑 `merge`。每波最多 3 次。

本波集成通过后 `child.remove` 删掉本波 dev 与 reviewer。

## 收尾

派 2 个 reviewer 审 `base..tip` 的全量 diff，角度同评审，另加跨任务交互与回归。role `reviewer`；brief 写运行目录、`spec.md`、`workflow/<slug>`、`base..tip`。

有 FAIL 时派新 dev 修（isolation，baseline 取当前 tip），把 findings 路径放进新 dev 的 brief；合并后重审。

通过后把 `git log --oneline base..tip` 写进 `log.md`，回报用户分支名与提交列表。

用 `workflow.run` 时 `finish` 输出日志、删 task 分支、删状态目录。

## 角色模板

`references/roles/<role>.md`，每个角色一份。`workflow.run spawn` 按 `role` 自动前置；直接 `child.spawn` 不会。brief 只写任务参数，不写角色规则。

## 资料来源

协议与角色设计的来源见 `~/.config/autolith/skills/workflow-run/references/sources.md`。
