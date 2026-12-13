# Blackout Story Mode — 设计计划

**项目**：Blackout: The Underground Table  
**文件位置**：`docs/story-mode-plan.md`  
**状态**：计划阶段，待实现  
**关联文件**：`Blackout.html`（主游戏文件，包含引擎与 UI）

---

## 1. 概述

现有游戏为“自由玩法”（Free Play）：玩家坐在一张桌子前，拥有固定筹码，可以无限次局，无终点，无叙事。

**Story 模式**将把游戏改为关卡制闯关：玩家扮演一个地下赌场的新人，一关一地挑战不同的对手和特殊规则。每关有独立的起始资金、通关目标、对手设定和叙事简介。通关后解锁下一关并获得奖励。

---

## 2. 核心设计

| 项目 | 说明 |
|------|------|
| 模式名称 | Story Mode（故事模式） |
| 入口 | 主菜单新增 `Story` 按钮，与 `Start Game` 并列 |
| 关卡形式 | 线性闯关，按顺序解锁 |
| 资金隔离 | Story 模式与 Free Play 的 bankroll 分开存档，互不干扰 |
| 存档方式 | `localStorage`（`blackout.storyProgress`） |
| 关卡数量 | 首版 5 关（可后续扩展） |

---

## 3. 关卡数据结构

所有关卡定义在 `STORY` 常量数组中，每个元素为一个关卡对象：

```ts
interface StoryChapter {
  id: string;                     // 唯一标识，如 'chapter-1'
  name: string;                   // 关卡显示名，如 'The Back Room'
  rival: string;                  // 对手名，如 'Fat Tony'
  intro: string;                  // 关卡叙事简介（显示在关卡卡片上）
  startBankroll: number;          // 本关起始筹码（分）
  maxRounds?: number;             // 最大局数限制（可选，无限则不填）
  goal: Goal;                     // 通关目标
  specialRules: string[];         // 特殊规则标识，如 ['noSplit', 'dealerHitsSoft17']
  reward: number;                 // 通关奖励筹码（分）
  unlock: string | null;          // 前置关卡 ID，null 表示初始解锁
}

interface Goal {
  type: 'bankroll' | 'rounds' | 'winStreak' | 'noBust';
  target: number;                 // 目标数值
  winStreak?: number;             // 当 type='winStreak' 时使用
}
```

### 3.1 目标类型（GoalType）

| 类型 | 含义 | 判定时机 |
|------|------|----------|
| `bankroll` | 筹码达到目标金额 | 每局结算后检查 |
| `rounds` | 在限定局数内累计赢 X 局 | 每局结算后检查 |
| `winStreak` | 连续赢 X 局，中途输一局重置 | 每局结算后检查 |
| `noBust` | 全程自己不能爆牌 | 任一自己手牌爆牌时立即失败 |

### 3.2 特殊规则（SpecialRules）

| 规则 | 效果 |
|------|------|
| `noSplit` | 禁用分牌按钮 |
| `noDouble` | 禁用加倍按钮 |
| `dealerHitsSoft17` | 庄家软 17 必须要牌（对玩家不利） |
| `halfBet` | 最低下注额减半 |

---

## 4. 首版 5 关设定

| 关卡 | 名称 | 对手 | 起始资金 | 目标 | 特殊规则 | 奖励 | 前置 |
|------|------|------|----------|------|----------|------|------|
| 1 | The Back Room | Fat Tony | $500 | Bankroll ≥ $1,000 | 无 | $500 | null |
| 2 | The Velvet Room | Madame Zora | $1,000 | Win 5 rounds within 15 | `noSplit` | $1,000 | chapter-1 |
| 3 | The Cellar | Silas the Silent | $1,500 | Win streak 3 | `noDouble` | $1,500 | chapter-2 |
| 4 | The Upper Table | Victor Cross | $2,000 | Bankroll ≥ $5,000 | `dealerHitsSoft17` | $2,500 | chapter-3 |
| 5 | The Boss Table | The House | $3,000 | Bankroll ≥ $10,000 within 20 | `noSplit` + `noDouble` | $5,000 | chapter-4 |

> 金额以上游币（分）为单位存储，显示时格式化为美元。

---

## 5. UI 变化

### 5.1 主菜单
新增按钮 `Story`，位于 `Start Game` 与 `Rules` 之间。

### 5.2 关卡选择界面（Story Map）
- 章节以卡片形式横向/纵向排列
- 每张卡片显示：章节名、对手名、简介、目标描述、奖励、进度条
- 已解锁：可点击进入；锁定：显示锁图标和前置要求
- 顶部显示玩家当前 Story bankroll

### 5.3 关卡进行中 HUD 新增
- 当前章节名与对手名（如 `Chapter 2 — The Velvet Room vs Madame Zora`）
- 目标进度条（如 `Bankroll: $850 / $1,000` 或 `Wins: 3 / 5` 或 `Streak: 2 / 3`）
- 剩余局数（如有 `maxRounds` 限制）

### 5.4 关卡结束弹窗
**胜利：**
- 显示“Chapter Cleared”
- 显示获得奖励（如 `+$500`）
- 自动将奖励加到 Story bankroll
- 自动解锁下一关（若有）
- 按钮：`Continue`（回到关卡选择）或 `Next Chapter`（直接进入下一关）

**失败：**
- 资金归零或局数用完：显示“Chapter Failed”
- 按钮：`Retry Chapter`（重置本关资金和进度）或 `Back to Map`

---

## 6. 游戏流程

```
主菜单 → 点击 Story → 关卡选择界面
  │
  ├─ 选择已解锁关卡 → 进入关卡（加载该关 startBankroll）
  │     │
  │     ├─ 正常打黑杰克（每局结算后判定关卡目标）
  │     │     │
  │     │     ├─ 目标达成 → 胜利弹窗 → 奖励入账 → 解锁下一关 → 回到关卡选择
  │     │     │
  │     │     ├─ 资金归零 / 局数耗尽 → 失败弹窗 → 重试或返回地图
  │     │     │
  │     │     └─ 玩家主动离开 → 保存当前进度，返回地图
  │
  └─ 锁定关卡 → 显示不可点击，提示前置要求
```

---

## 7. 存档与进度（localStorage）

Key: `blackout.storyProgress`

内容示例：
```json
{
  "unlocked": ["chapter-1", "chapter-2"],
  "completed": ["chapter-1"],
  "currentChapter": "chapter-2",
  "chapterState": {
    "chapter-2": {
      "bankroll": 1250,
      "roundsWon": 3,
      "currentStreak": 1,
      "maxStreak": 2,
      "roundsPlayed": 7,
      "busted": false
    }
  },
  "storyBankroll": 2250
}
```

- 退出关卡或刷新页面时自动保存
- `restart()` 仅在点击“重新开始”整个 Story 时清除所有进度

---

## 8. 实现步骤（建议顺序）

1. **新增 `STORY` 常量与 `StoryManager` 类**（放在 `Blackout.html` 的引擎部分之后，UI 脚本之前）
   - 关卡数据、目标判定逻辑、特殊规则开关
2. **在 Game 类中加入 `storyMode` 标志与 `chapterId`**
   - 普通模式与 Story 模式共享同一个 `Game` 引擎，通过标志区分
3. **添加 UI 界面**
   - 主菜单 `Story` 按钮
   - 关卡选择界面 HTML（章节卡片、锁定状态、进度条）
   - 关卡 HUD 进度显示
   - 胜利/失败弹窗
4. **关卡状态机集成**
   - 进入关卡：根据 `chapterId` 初始化 bankroll、目标、规则
   - 每局结算后：调用 `StoryManager.checkGoal()` 判定胜负
   - 胜利：发放奖励、解锁下一章、保存进度
5. **localStorage 读写**
   - 进入 Story 界面时读取进度
   - 每局结束后保存进度
6. **按钮与快捷键联动**
   - Story 界面导航（返回、进入关卡、重试）
   - 键盘快捷键在 Story 模式下保持不变（H/S/D/P/R）
7. **推送到 GitHub，GitHub Pages 自动部署**

---

## 9. 验收标准

- [ ] 主菜单可见 `Story` 按钮，点击可进入关卡选择界面
- [ ] 第 1 关默认解锁，其余关卡锁定
- [ ] 进入关卡后，HUD 显示章节名、对手名、目标进度
- [ ] 达成目标后弹出胜利窗，奖励正确入账，下一关解锁
- [ ] 资金归零或局数用完后弹出失败窗，可重试
- [ ] 刷新页面后 Story 进度保留（bankroll、已解锁关卡、已完成关卡）
- [ ] Free Play 模式不受 Story 模式影响，bankroll 分开存储
- [ ] 部署到 GitHub Pages 后，Story 模式在浏览器中可正常运行（含离线 PWA）

---

## 10. 后续扩展方向（不在首版范围内）

- 剧情对话文本（每关前后的过场文字）
- 解锁新筹码面额或新卡牌背面
- 成就系统（如“连续 5 局不爆牌”）
- 每日挑战关卡
- 导出/导入存档

---

**本文档为计划阶段，实施前可根据实际开发情况调整关卡数量、目标类型或 UI 布局。**  
确认后可按第 8 节步骤开始编码。