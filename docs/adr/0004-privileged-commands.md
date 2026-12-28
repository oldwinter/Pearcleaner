# ADR-0004 特权命令优先走 XPC 助手，失败时回退到系统授权

## 背景

`69afadf` 记录了助手此前未验证连接来源的问题。`e04baeb` 增加了系统授权回退。优先尝试助手的原因未知（rationale unknown）。

## 决策

主应用通过 `SMAppService` 管理助手。助手接受 XPC 连接前比较双方的签名证书。常规 `runSUCommand` 调用优先使用已安装的助手，助手未安装或返回失败时改用 Authorization Services。

## 状态

已采用

## 后果

安装助手后仍可能遇到系统密码提示。CLI 检查助手状态时使用 `skipHelperCheck` 直连助手，系统授权成功不会被误算为助手可用。

## 依据

- 源码见 [HelperToolManager.swift](../../Pearcleaner/Logic/HelperToolManager.swift#L235)、[main.swift](../../PearcleanerHelper/main.swift#L29)、[CodesignCheck.swift](../../PearcleanerHelper/CodesignCheck.swift#L21)、[Utilities.swift](../../Pearcleaner/Logic/Utilities.swift#L842)、[CLI.swift](../../Pearcleaner/Logic/CLI.swift#L350)。
- 提交见 [`561867f`](https://github.com/oldwinter/Pearcleaner/commit/561867f5d5da6b86644f46415c2cbb93de224f26) 引入助手和 XPC，[`69afadf`](https://github.com/oldwinter/Pearcleaner/commit/69afadfa95791cb998118ca35c227007b230b984) 增加客户端签名检查，[`e04baeb`](https://github.com/oldwinter/Pearcleaner/commit/e04baebb3165174b068292193afe76a8a2b5c93b) 加入系统授权回退。
