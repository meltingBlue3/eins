# 美术管线

## 流程

1. **出图**：在 Claude 会话里调用 Magpie 的 `generate_image`（默认模型 `codex/gpt-image-2`）。原图存到 `art_src/raw/<画风>/`。
   - `units.png`：5 名角色一排，透明背景，1536×1024，顺序是 剑士、盾卫、弓手、术士、医师。
   - `enemies.png`：一排 5 个，透明背景，1536×1024，顺序是 雾团、雾犬、雾甲、雾门、灯塔。
   - `tiles.png`：2×2 四宫格，1024×1024，顺序是 地面（左上）、高台（右上）、海面（左下）、墙面（右下）。
2. **切图**：`python tools/art/process_style.py <画风>`。脚本做这几件事：
   - 按列切开每个物件，去掉旁边物件漏进来的碎片和边缘杂色。
   - 角色统一缩放到 88 像素高，按 2 倍尺寸存进 `assets/art/<画风>/`。
   - 像素画风会重新对齐到真实的像素网格。
   - 按 `STYLE_FX` 处理可读性（v0.2.1 起）：
     - 我方加墨线 + 琥珀色灯光描边，雾兽加深紫墨线。
     - 地块降饱和、降对比，好让角色比背景突出。
   - `keyart.png`（标题主视觉）和 `paper.png`（HUD 纸张纹理）存成 `ui/*.jpg`。
   - 主视觉出图时，把 `units.png`、`enemies.png` 作为参考图传进去，人物就能和游戏里一致。
   - UI 套件（v0.3 起），原图在 `art_src/raw/watercolor/`：
     - `logo.png`：书法标题字，透明背景。
     - `ui_button.png`、`ui_panel.png`、`ui_ribbon.png`：空白的按钮、面板、彩带，正面对称，透明背景。切成 1 倍尺寸的九宫格素材。
     - `ui_icons.png`：一排 8 个图标。
     - 提示词要写明「empty center, no text, symmetrical」，否则中间会画上东西，九宫格就拉伸不了。
3. **导入并自检**：
   - `godot_console --headless --path . --import`
   - `godot_console --path . -- --autoshot=<目录>`：同一帧会给每套画风各截一张图。
4. **出对比图**：`python tools/art/compare_styles.py <截图目录> docs/acceptance/v<版本>`
5. **评审**：Claude 自己看对比图和截图。制作人 2026-11-30 起停用了 Gemini（agy），不要再调用。

游戏里的接入点：
- `scripts/art_style.gd`：画风列表；找不到贴图时自动退回灰盒画法。
- `battle_screen.gd`：绘制地块、角色、敌人、道具。
- `unit_card.gd`：卡片上的头像。

## 提示词（v0.2.0）

三套画风共用同一组内容描述，只替换开头的**画风句**。

**画风句**
- A 赛璐璐：`Clean modern anime cel-shaded illustration, crisp dark outlines, flat colors with one hard shadow tone, bright saturated palette, polished mobile game unit sprite art.`
- B 水彩：`Soft hand-painted watercolor and gouache storybook illustration, gentle colored-pencil linework, muted misty teal and warm amber palette, painterly texture only inside the shapes, clean edges.`
- C 像素：`Hi-bit pixel art sprites, chunky clean square pixels on a coarse grid, limited 32-color palette, no anti-aliasing, no blur, no gradients, retro 16-bit console tactics RPG look.`

**角色**：一排 5 个 Q 版全身角色，约 2.5 头身，3/4 侧面朝右，脚底对齐，透明背景，无文字。
- 统一元素：深海军蓝外套、黄铜扣、琥珀色小灯笼徽记，外加各自的强调色。
- 剑士：银色短发，橙色围巾 `#e07b4f`，弯刀。
- 盾卫：黄铜铠甲，蓝边 `#4f8fd8`，灯塔透镜样式的大圆盾。
- 弓手：水手贝雷帽，长辫子，绿斗篷 `#6cbf5a`，长弓。
- 术士：兜帽长外套，紫色内衬 `#a46ee0`，杖头挂着装紫焰的笼灯。
- 医师：白围裙，金黄腰带 `#f2d16b`，绿光小提灯，挎包上有叶子徽记。

**敌人和道具**：一排 5 个，透明背景，生物朝右。
- 雾团：淡紫雾气凝成的圆团，青色发光眼睛。
- 雾犬：灰紫雾气组成的瘦狼，拖着雾尾。
- 雾甲：裹着生锈、长满藤壶的船壳铁甲的巨大雾怪。
- 雾门：残破的石砌港口拱门，门里是猩红偏紫的雾漩涡。
- 灯塔：白色塔身配海军蓝环带，塔顶亮着琥珀色的灯。

**地块**：2×2 四宫格，俯视正交视角，可无缝平铺。
- 左上：港口石板。
- 右上：带黄铜铆钉的木栈道。
- 左下：起雾的深色海面。
- 右下：长青苔的码头石墙。

## 动画（v0.4.0）

立绘都是单张图。动作不是逐帧画的，而是程序把立绘切成 4×8 的网格，每帧弯折网格：
- 脚底一排固定在地上，越往上弯得越多。所以身体前倾、后仰、呼吸、跳起落地时，看起来像在用力，而不是一张卡片在平移。
- `scripts/anim/puppet.gd`：把一张图按姿势（位移、拉伸、前倾、旋转、飘动、闪色）画成网格。
- `scripts/anim/motion.gd`：根据战斗状态和事件算出每个角色每一帧的姿势。前摇直接读 sim 的攻击计时器，所以出手那一帧一定对上真实的伤害。
- 调动作幅度：`godot_console --path . -- --poses=<目录>` 会输出全部角色和雾兽的关键帧总览（units.png、enemies.png）。
- 看真实战斗：先运行 `godot_console --path . --fixed-fps 30 -- --clip=<目录> --clip-at=<秒> --clip-len=<秒>` 录下每一帧，再用 `python tools/art/frame_sheet.py sheet|gif <目录> <输出> --box x0 y0 x1 y1` 拼成总览图或动图。

以后要做真正的逐帧动画，有两条路：
- 在 Magpie 里接一个视频模型，从立绘生成动作视频，再切成帧。
- 把立绘拆成头、身体、手臂、武器几个部件，用 Godot 自带的 Skeleton2D 做骨骼动画。这条路不需要付费工具，但要重新出分层的原图。

## 骨骼动画（v0.4.1 起）

业内做法：拆层立绘加骨骼动画，原理和 Spine 相同。我们用自己的轻量播放器 `scripts/anim/rig.gd`，因为战斗画面是按前后顺序统一绘制的，用 Godot 的节点式骨骼不好插进去。

1. **出部件图**：把这个角色原来的立绘作为参考图，用 Magpie 让它把角色拆成部件，平铺在一张图上。
   - 尺寸 1536×1024，透明背景，存到 `art_src/raw/<画风>/rigs/<角色>_parts.png`。
   - 提示词的关键句（剑士那张一次就成了，可以照抄）：
     - 「Character parts sheet for 2D cut-out skeletal animation」
     - 「Draw every body part as its own separate, complete piece … No piece may touch or overlap another」
     - 「Ends of limbs that will be hidden under other pieces must still be fully painted」
     - 「Every piece upright and unrotated」
   - 再逐条列出部件：头（不含脖子）、身体（不含头和手臂）、下摆、飘带类、近侧大臂、近侧小臂和手、远侧整条手臂、两条腿、武器（竖直朝上）。
2. **切参考图**：从原来的立绘排图里切出这个角色，存成 `art_src/raw/<画风>/rigs/<角色>_ref.png`。切法要和游戏贴图一样（`process_style.py` 的 `split_row` + `crop`），这样参考图上的像素坐标能直接换算到游戏里。
3. **写骨骼源文件** `art_src/rigs/<角色>.json`：部件框、每个部件里的关节点（pivot）、骨骼父子关系、绘制顺序、射击点、刀光，以及动作片段。
   - 部件框可以自动找：部件图上每个不相连的色块就是一个部件。
   - 可选字段：`scales` 分部件缩放；`erase` 擦掉画死的地方；`ink: null` 不加墨线；`rim` 换外描边颜色（雾兽用冷色深描边）；`strings` 弓弦。
4. **把骨骼对到原立绘上**，两个工具配合用：
   - `python tools/art/rig_fit.py <角色> --place 骨骼=x,y,角度 ...`：把这根骨骼的关节放到参考图的 (x, y) 像素上，并转到给定角度。手臂、武器、披风这类姿势和部件图不一样的，用这个手动放。
   - `python tools/art/rig_fit.py <角色> --bones 头,身体,...`：让程序在原立绘上搜索每个部件最合适的位置、角度和大小，并写回源文件。适合头、身体、下摆、腿这类露在外面、姿势没变的部件。
   - `python tools/art/rig_preview.py <角色> <输出.png> --only red`：不开 Godot，直接出原立绘和骨骼静止姿势的叠图。原立绘是红色，骨骼是青色，对齐的地方是灰色，哪里偏了一眼就能看出来。还会打印两个轮廓的重合度（IoU），剑士 0.81，v0.4.5 的五个角色在 0.82–0.93。
5. **动作片段**：待机 idle，前摇 windup（按 0–1 进度播放），出手 strike（第 0 秒就是命中那一刻），受击 hurt，落地 land，倒下 down；雾兽还有行走 walk（按走过的距离播放，每个整数秒落一次脚，和脚下扬尘对齐）。
   - 关键帧都是相对静止姿势的偏移量，所以可以叠加。
   - 角度顺时针为正。朝右站着时，躯干转正数是前倾；垂下的手臂转负数是往前抬。
6. **生成**：`python tools/art/rig_build.py <角色>`，新图要先 `godot_console --headless --path . --import` 导入一次。
7. **检查**：`godot_console --path . -- --poses=<目录>`，每个有骨骼的角色出两张图，再用 `--clip` 录一段实战。
   - rig_<角色>.png：原立绘、静止、待机（雾兽是行走）、前摇、出手、受击、倒下的对比。
   - rig_zoom_<角色>.png：静止、前摇、出手的大特写，专门看关节有没有接好。

关节和层级的经验（v0.4.2–v0.4.5）：
- **先对着原立绘弄清「谁压在谁上面、哪条肢体挂在哪一侧」，再拼装、再做动作。** 剑士的上身是短披肩，近侧持刀手臂要挂在灯笼这一侧的披肩下，远侧手臂挂在对侧；两条腿也要区分前后朝向。
- **交付前把静止骨骼半透明叠在原立绘上比一遍。** 身高、头身比、武器长度、腰带位置都要对上。只看层级是不够的，v0.4.4 的手臂挂反、腿装反、比例偏大都是叠图才看出来的。
- **AI 部件图各件的相对比例常有偏差**，用 `scales` 分部件对齐。术士的披肩、医师的裙子都比头大出三成以上。
- **重复的部分要去掉**：大臂和小臂都画了袖口时，裁掉大臂那个；手臂部件自带包带、包也自带提手时，擦掉手臂上那个。
- 袖子、裤腿这类「套在外面」的部件，要画在里面那截肢体的上一层，小臂从袖口里伸出来。
- 披肩外缘、袖口内侧常被画成实心深色，用 `erase` 椭圆（可以带旋转角）擦透明，但别擦过头。
- **上衣盖住腰带时，把上衣画在下摆的下面一层**（术士、医师），腰带就会压在上衣下沿上面。
- 动作要服从层级：上臂留在披肩下，小臂和武器在身前挥动时画在披肩之上；实在要临时换层，动作片段可以写 `raise`（类似 Spine 的绘制顺序关键帧）。
- **弓弦不要画在弓上**：AI 会画成直的。擦掉，改用 `strings` 在游戏里实时画，从两个弓梢连到箭尾；箭射出去（箭缩成 0）时弦自动绷直。
- **雾、烟这类到处都一样的质感，自动对位会乱跑**，雾甲全靠 `--place` 手动放。
