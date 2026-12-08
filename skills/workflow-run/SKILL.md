---
name: workflow-run
description: 用 workflow.run 编排交付时：spec 状态机驱动。
---

## 工具调用

| 动作 | 调用 |
|---|---|
| 派子代理 | `child.spawn` `{name, task, context?, isolation?}` |
| dev 隔离 | `isolation: {"baseline": "<sha>", "artifactKind": "commit-range"}` |
| 追加消息（修复轮） | `channel.send` `{channel: "@dev-<id>", text}` |
| 删除子代理 | `child.remove` `{children: ["dev-<id>", ...]}` |
| git 命令 | `shell.run` `{command, directory}` |
| 读产物 | `resource.read` `{uri: "workspace:.agent-workflow/<slug>/..."}` |
| 波次进度 | `plan.update` `{steps}` |
| 任务图状态机 | `workflow.run` `{action, directory, slug, ...}` |

`child.spawn` 没有 `model`/`effort` 字段。子代理的 model 取自父代理配置；effort 在 spawn 时取 `*task-default-reasoning-effort*`，不是父代理当前 effort。要换 effort，在 spawn 前绑定这个变量，或等子代理 idle 后用 `child.update`。spawn 后主代理自动订阅该子代理，结束时收到回报，不用轮询。`task` 放 brief 全文，路径只作补充。

`workflow.run` 由扩展提供。`child.spawn`、`child.rename/update/remove/worktree`、`job.*` 由同一个 `task-orchestrator` 注册，它只管运行时。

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
- `brief` 是路径时先找 `.agent-workflow/<slug>/`，再找仓库根；否则当纯文本。brief 放角色模板与任务正文。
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

与用户对话，写 `spec.md`：目标、验收判据、非目标、约束。每条判据在交付时能判真假。不写实现方案。用户确认 spec 后才派活。

## 架构

派 architect 子代理，无 isolation，名字 `architect`。任务正文取 `references/roles.md` 的 architect 段，补 spec 路径与运行目录。

产出 `architecture.md`、`plan.md`、`tasks/<id>-brief.md`。plan.md 每行一个任务：id、波次、依赖、涉及文件、验收判据。

## 架构门禁

派一个 reviewer，无 isolation，名字 `gate`。任务正文取 `references/roles.md` 的门禁段。结果写 `reviews/architecture.md`。

REVISE 时把该文件路径发回 architect channel 改，最多 2 轮。仍 REVISE 就停，把 findings 给用户。

## 实施

用 `workflow.run` 时，把 plan.md 转成任务图 JSON：phase 按波次，dependsOn 按依赖，role `dev`，brief 指到 `tasks/<id>-brief.md`，maxParallel 取波次大小。`init` 后 `next` 取 ready，`spawn` 派发；每个 dev 回报后 `complete`，带 SHA。

- 名字 `dev-<id>`。
- `isolation`：`{"baseline": "<git rev-parse HEAD 的结果>", "artifactKind": "commit-range"}`。
- 任务正文 = brief 全文 + `references/roles.md` 的 dev 段。

dev 回报失败时把原因写进 `log.md`，该任务不派 reviewer，问用户。

## 评审

用 `workflow.run` 时，在任务图里加 reviewer 任务：role `reviewer`，dependsOn 对应 dev 任务，brief 写 `task/<id>` 与角度。spawn 后 `complete`；票齐后 `verify`。

任务正文取 `references/roles.md` 的 reviewer 段，补任务 id、`task/<id>`、brief 路径、角度。

reviewer 只写 `reviews/<id>-<角度>.md`，不改代码。回报 `PASS` 或 `FAIL <blocker 数>`。

## 修复

有 FAIL 时把 findings 文件路径发回原 dev channel。dev 追加 commit 后回报新 SHA，用新 SHA 更新 `task/<id>`。

同一批 reviewer 重判自己列的 findings。每任务最多 3 轮；仍 FAIL 就停，把 findings 给用户。

`workflow.run` 的 `retries` 只处理任务级失败，不处理 review findings；findings 走原 dev channel。

## 集成

用 `workflow.run` 时，`merge` 按 spec 顺序合并已完成的 dev 分支，跑 `merge.test`。

冲突就地解决；需要设计判断时回报冲突文件与双方分支。把冲突文件发回对应 dev，dev 改完回报新 SHA，重跑 `merge`。每波最多 3 次。

本波集成通过后 `child.remove` 删掉本波 dev 与 reviewer。

## 收尾

派 2 个 reviewer 审 `base..tip` 的全量 diff，角度同评审，另加跨任务交互与回归。任务正文用 reviewer 段：brief 换成 `spec.md`，分支换成 `workflow/<slug>`，diff 用 `base..tip`。

有 FAIL 时派新 dev 修（isolation，baseline 取当前 tip），合并后重审。

通过后把 `git log --oneline base..tip` 写进 `log.md`，回报用户分支名与提交列表。

用 `workflow.run` 时 `finish` 输出日志、删 task 分支、删状态目录。

## 主代理纪律

- 不读源码、不改代码、不跑测试。
- 只读 spec、architecture、plan、子代理回报与 review 结论。
- 派活给路径与判据，不贴 diff。

## 角色模板

见 `references/roles.md`。派活时把对应段落整段放进 `child.spawn` 的 `task` 或任务 brief，尖括号处替换成实际值。
