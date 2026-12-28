# ADR-0001 应用扫描和孤立文件扫描共用例外规则

## 背景

VS Code 与 Insiders 的文件名有重叠。提交 `f2a59f4` 记录了卸载 VS Code 时误选 Insiders 文件的问题。两种扫描为何共用一张规则表，原因未知（rationale unknown）。

## 决策

在通用匹配之外，用 `Condition` 按应用标识符声明关键词和指定路径。查找应用文件时，规则可以纳入或排除候选项。反向扫描时，若已安装应用匹配该规则，命中 `include` 或 `includeForce` 的路径就从孤立文件候选中排除。

## 状态

已采用

## 后果

新增包含规则时，两种扫描的结果都可能改变。反向扫描只读取包含规则，正向的 `exclude` 不会自动把文件判为孤立文件。

## 依据

- 源码见 [Conditions.swift](../../Pearcleaner/Logic/Conditions.swift#L131)、[AppPathsFetch.swift](../../Pearcleaner/Logic/AppPathsFetch.swift#L369)、[ReversePathsFetch.swift](../../Pearcleaner/Logic/ReversePathsFetch.swift#L257)。
- 提交见 [`eefd084`](https://github.com/oldwinter/Pearcleaner/commit/eefd0848f174a3a4fd19c2638935fb65ea890c2f) 调整正向匹配，[`0a8368a`](https://github.com/oldwinter/Pearcleaner/commit/0a8368aecba279f802b143be1c313fd5aed159e6) 调整反向排除，[`f2a59f4`](https://github.com/oldwinter/Pearcleaner/commit/f2a59f4fa595620cd505a1ebe0c39344f5ed251a) 拆分 VS Code 规则。
