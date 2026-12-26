# 我的血压 (My Blood Pressure)

这是一个使用 Flutter 开发的个人血压管理应用程序，旨在帮助用户轻松记录、追踪和分析血压数据，关注心血管健康。

本仓库是基于 [earstrive/my-blood-pressure](https://github.com/earstrive/my-blood-pressure) 的个人定制版，在原版基础上增加了报表分析、气温记录、WebDAV 备份等功能（见下文「定制版新增功能」）。应用包名为 `com.example.my_blood_pressure.harbor`，可与原版共存安装。

## ✨ 主要功能

*   **📊 仪表盘 (Dashboard)**
    *   直观展示血压数据的统计信息和趋势。
    *   显示最近更新时间和数据概览。
    *   首页趋势图为最近 14 天早上/下午两个时段的箱形图加中位折线；「查看全部」跳转到报表页。
    *   摘要卡片按规则计算（不用 AI）总结最近 7 天早上/下午低压的均值、水平和升降趋势。

*   **📝 记录管理**
    *   **添加记录**：轻松录入收缩压（高压）、舒张压（低压）、心率以及备注信息。
    *   **历史记录**：查看所有过往的测量数据列表，最近记录、历史、数据管理界面均显示气温。
    *   **标签分类**：支持为每条记录添加标签（如“晨起”、“服药后”、“运动后”），便于分类分析。

*   **⚙️ 标签管理**
    *   用户可以自定义标签（添加、修改、删除）。
    *   支持设置标签名称和颜色，个性化管理记录场景。

*   **⏰ 智能提醒**
    *   支持设置每日测量提醒。
    *   **智能逻辑**：如果当天已经记录过血压，系统将自动跳过当天的提醒，避免打扰。

*   **📤 数据导出**
    *   支持将所有血压记录导出为 CSV 文件（包含气温列），也支持导入 CSV / 备份文件迁移数据。
    *   方便用户备份数据或与医生分享健康记录。

*   **🎨 个性化设置**
    *   支持更换用户头像（内置多种健康相关图标）。
    *   蓝色水晶效果应用图标。

## 🆕 定制版新增功能

*   **🚀 桌面快捷方式直达新增记录**
    *   长按应用图标可直达「新增血压记录」界面，也可在设置里把快捷方式固定到桌面，一点就进录入页。

*   **📈 报表页（箱形图分析）**
    *   底部导航新增「报表」页：上图高压、下图低压，横轴为日期。
    *   按可自定义的测量时段分组（默认早上 6:00–9:00 / 中午 11:30–14:30 / 下午 16:00–19:00，可改名、改时间、增删，最多 5 个）；每个时段有复选框，可只隐藏不删除。
    *   同一天不同时段的箱子叠在同一天、半透明区分；箱体为四分位距（Q1–Q3），箱内线为中位数，须线为最小–最大，单次测量显示为小点。
    *   每个时段有一条细实线连接逐日中位数，看趋势走向。
    *   每 10 mmHg 一条虚线网格；参考线：高压 120/140、低压 80/90。
    *   日期范围默认最近 7 天，可切 14/30 天或自定义区间。
    *   点任意箱子查看详情：最大/最小/中位数/均值/Q1/Q3/次数/平均气温，以及该时段每次测量的时间、血压、心率、气温、标签和备注。
    *   高压、低压各有全屏按钮：横屏单图铺满，筛选标签缩小简化浮在图内，点箱子参数浮在图内左下角。

*   **🌡️ 气温记录**
    *   每条记录可存测量时刻的当地气温（数据库 `temperature` 字段，CSV 与 WebDAV 备份均携带）。
    *   新增记录时用手机粗略定位（`ACCESS_COARSE_LOCATION`，最小权限）取当地当时气温；**没有写死的默认地点，拿不到定位就不填，绝不猜地区**。
    *   气温数据来自 [Open-Meteo](https://open-meteo.com/) 免费逐小时接口（无需密钥，历史走 archive、近几天走 forecast，取最接近整点）。
    *   报表页有「补全气温」按钮，按手机当前粗略定位给缺气温的存量记录批量补齐。
    *   报表图上叠加气温线：每个时段一条同色半透明点线（无折点），右轴为 °C，可用复选框显示/隐藏；时段颜色在标签与图中严格一致。

*   **☁️ WebDAV 备份与恢复**
    *   设置里填 WebDAV 地址、账号和密码（建议用服务商的第三方应用密码），一键把全部记录、标签及报表设置备份为 JSON 到自己的网盘，也可从网盘恢复；密码只存在应用私有数据库里。
    *   坚果云注意：地址要指向同步文件夹（如 `https://dav.jianguoyun.com/dav/我的坚果云/`），填根目录 `.../dav/` 会自动补上文件夹名。
    *   安全防护：空的/损坏的备份文件会被拒绝、本机数据不动；恢复/导入前自动留本机快照，设置里可「撤销上次恢复/导入」；本机没有记录时禁止备份，避免覆盖服务器上的好备份。

## 🛠️ 技术栈

本项目基于 Flutter 构建，使用了以下关键技术和库：

*   **核心框架**: [Flutter](https://flutter.dev/)（本定制版用 Flutter 3.38.10 构建）
*   **状态管理**: [Riverpod](https://riverpod.dev/) (`flutter_riverpod`)
*   **本地存储**: [SQLite](https://pub.dev/packages/sqflite) (`sqflite`)
*   **图表展示**: [FL Chart](https://pub.dev/packages/fl_chart) (`fl_chart`)；报表箱形图为自绘（`CustomPainter`，fl_chart 无箱形图）
*   **本地通知**: [Flutter Local Notifications](https://pub.dev/packages/flutter_local_notifications) (`flutter_local_notifications`)
*   **气温数据**: [Open-Meteo](https://open-meteo.com/) 免费接口（`dart:io` HttpClient，无新增依赖）
*   **WebDAV**: `dart:io` HttpClient 实现 Basic 认证的 PUT/GET/MKCOL，无新增依赖
*   **数据导出**: `csv` 生成 CSV，`share_plus` 调用系统分享
*   **UI 组件**: `font_awesome_flutter`、`google_fonts`、`image_picker`

## 📂 项目结构

```
lib/
├── models/          # 数据模型 (BloodPressureRecord，含 temperature)
├── providers/       # Riverpod 状态管理
├── screens/         # UI 页面
│   ├── dashboard_screen.dart       # 主界面容器 (底部导航：首页/历史/报表/设置)
│   ├── home_screen.dart            # 首页 (14 天箱形趋势 + 低压趋势总结)
│   ├── history_screen.dart         # 历史记录页
│   ├── report_screen.dart          # 报表页 (箱形图/中位线/气温线/全屏)
│   ├── add_record_screen.dart      # 添加记录页 (保存时自动填气温)
│   ├── data_management_screen.dart # 数据管理 (气温查看/编辑)
│   ├── settings_screen.dart        # 设置页 (WebDAV、导入导出、快捷方式)
│   └── tag_management_screen.dart  # 标签管理页
├── services/        # 核心服务
│   ├── database_helper.dart        # 数据库操作 (含气温字段迁移)
│   ├── notification_service.dart   # 通知服务管理
│   ├── shortcut_service.dart       # 桌面快捷方式
│   ├── weather_service.dart        # Open-Meteo 气温 (粗略定位)
│   └── webdav_backup_service.dart  # WebDAV 备份/恢复
└── main.dart        # 应用入口
```

## 🚀 快速开始

1.  **环境准备**
    确保本地已安装 Flutter SDK（本定制版用 3.38.10 构建验证；过新的 Flutter 可能与旧依赖不兼容）。

2.  **获取代码**
    ```bash
    git clone https://github.com/Dahliafit/my-blood-pressure.git
    cd my-blood-pressure
    ```

3.  **安装依赖**
    ```bash
    flutter pub get
    ```

4.  **运行应用**
    连接 Android 模拟器或真机，运行：
    ```bash
    flutter run
    ```

5.  **打包发布版**
    发布签名需自备 keystore，在 `android/key.properties` 中配置（该文件与 `*.jks` 已在 `.gitignore` 中，不要提交）。注意仓库暂未包含图标 PNG 文件，打包前需自行补上 `android/app/src/main/res/mipmap-*/` 下的图标。

## 📄 许可证

本项目为个人学习和开发项目，基于 [earstrive/my-blood-pressure](https://github.com/earstrive/my-blood-pressure) 修改。
