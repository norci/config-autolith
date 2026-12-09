# 多代理协议资料来源

本文件记录 `SKILL.md` 的“适用”与“协议”两节所依据的资料。每条给出来源、链接、要点，以及落到本技能的规则。检索日期：2026-12-09。

## 来源

| 来源 | 链接 | 主要贡献 |
|---|---|---|
| AWS Well-Architected Agentic AI Lens, AGENTOPS01-BP02 | https://docs.aws.amazon.com/wellarchitected/latest/agentic-ai-lens/agentops01-bp02.html | handoff data contract、升级分类、超时与监控 |
| Microsoft Copilot Studio, multi-agent patterns | https://learn.microsoft.com/en-us/microsoft-copilot-studio/guidance/multi-agent-patterns | single response principle、subagent 指令约束 |
| Anthropic, multi-agent research system | https://www.anthropic.com/engineering/multi-agent-research-system | orchestrator-worker、token 成本、适用边界 |
| A2A specification | https://a2a-protocol.org/latest/specification | Task/Message/Artifact 分离、任务生命周期 |
| LangChain, handoffs | https://docs.langchain.com/oss/python/langchain/multi-agent/handoffs | handoff 的 tool/state 表达、跨 turn 状态 |

## 1. AWS Well-Architected Agentic AI Lens — AGENTOPS01-BP02

链接：https://docs.aws.amazon.com/wellarchitected/latest/agentic-ai-lens/agentops01-bp02.html

要点：

- handoff 是 data contract，不是一句“交给你了”。至少包含 task description、completed work、memory artifacts、handoff reason。
- schema 要版本化，接收方按版本解析。
- 区分 agent-to-agent handoff（能力不匹配）与 agent-to-human escalation（低置信、高风险、重试耗尽）。
- deadlock 与 timeout 要自动处理，不能靠人盯。
- 监控 handoff latency、context completeness、success rate。

落到本技能：

- peer 消息只带任务 id、轮次、artifact 路径、要对方做什么。
- 回报用 `PASS` / `FAIL` / `BLOCKED` 三态；`BLOCKED` 是升级到人。
- 同一任务 15 分钟无回报 nudge，再 10 分钟删掉重派或问用户。
- `log.md` 记录每次 handoff 与轮次。

## 2. Microsoft Copilot Studio — multi-agent patterns

链接：https://learn.microsoft.com/en-us/microsoft-copilot-studio/guidance/multi-agent-patterns

要点：

- single response principle：只有 parent agent 回复用户，subagent 不直接回复用户。
- 每个 subagent 的指令里声明它是 subagent，不直接回复用户。
- 用 MUST / DO NOT / NEVER 写硬约束。
- 每个 subagent 的知识源不重叠。
- 不要为每个子任务建 agent；只有需要独立上下文或独立工具时才拆。

落到本技能：

- 每个角色模板第一行写“子代理。不直接回复用户；结论回报 `@parent`”。
- “适用”一节写明单任务或强耦合改动直接做。

## 3. Anthropic — multi-agent research system

链接：https://www.anthropic.com/engineering/multi-agent-research-system

要点：

- orchestrator-worker：lead agent 拆任务，worker 独立 context 执行，lead 汇总。
- worker 的 context 独立、聚焦，不继承主线的全部历史。
- 多代理约 15x token；适合 breadth-first、可并行、高价值任务。
- coding 任务可并行度低，代理之间的实时协调仍弱。
- 评测看端到端结果，不只看单个 worker。

落到本技能：

- 主线是控制面，子代理是数据面。
- 同波次任务的文件不重叠；重叠就拆波次。
- 评审用多角度 reviewer，不用一个 reviewer 包打天下。
- 不把强耦合改动拆成多 agent。

## 4. A2A — Agent2Agent Protocol

链接：

- 规范：https://a2a-protocol.org/latest/specification
- Task 对象：https://a2a-protocol.org/specification/#61-task-object
- 任务生命周期：https://a2a-protocol.org/latest/topics/life-of-a-task

要点：

- Task 是有状态的对象：id、status、artifacts、messages。
- Message 用于轻量交互、澄清、状态更新，不承担交付物。
- Artifact 是交付物，和消息分离。
- 任务有明确生命周期：submitted → working → input-required → completed / failed / canceled。
- Agent Card 用于发现能力。

落到本技能：

- 任务 id + 轮次做 handoff 的稳定键。
- findings / review 写文件（artifact），消息只发路径。
- `BLOCKED` 对应 input-required，不猜。
- 重试用 `r<轮次>`，不覆盖旧 artifact。

## 5. LangChain — handoffs

链接：https://docs.langchain.com/oss/python/langchain/multi-agent/handoffs

要点：

- handoff 可以用 tool call 表达，也可以用 state variable 表达。
- state 跨 turn 保留，接收方能看到交接时的上下文。
- handoff 的目标是一个 agent，不是一段自由文本。

落到本技能：

- 主线用 `go <task> r<轮次>` 显式发起修复轮次。
- reviewer 的 findings 文件是交接状态，dev 读全集再改。
- `re-review` 由主线显式发起，避免评审循环失控。

## 补充阅读

- Couchbase, agent handoff schema design：https://www.couchbase.com/blog/agent-handoff-schema-design-for-multi-agent-systems
- AWS, taxonomy of multi-agent design patterns：https://aws.amazon.com/blogs/machine-learning/taxonomy-of-multi-agent-design-patterns-anti-patterns-and-lessons-from-manufacturing
- OpenAI Agents SDK, handoffs：https://openai.github.io/openai-agents-js/guides/handoffs
- Microsoft Learn, configure agent handoff collaboration protocols：https://learn.microsoft.com/en-us/training/modules/aaai-apply-task-decomposition-multi-agent-azure/4-configure-agent-handoff-collaboration-protocols
