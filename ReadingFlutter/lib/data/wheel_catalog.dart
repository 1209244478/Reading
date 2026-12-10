import 'models.dart';

/// 编辑页表情选择器用的表情库（按情绪 / 饮食 / 活动 / 出行 / 自然等分组，
/// 覆盖常见选择困难场景）。
const wheelEmojis = <String>[
  // 表情与人物
  '😀', '😃', '😄', '😁', '😆', '😂', '🤣', '🥰', '😍', '😘',
  '😎', '🤓', '🧐', '🤔', '🤨', '😏', '😴', '😪', '🥳', '😭',
  '😤', '😡', '🥺', '😱', '🤯', '😇', '🤗', '🤩', '🙃', '😜',
  '👍', '👎', '👏', '🙌', '🤝', '🙏', '💪', '✌️', '🤞', '👌',
  '🤟', '🫰', '🙋', '🤷', '🤦', '👀', '🧠', '👑', '🦸', '🧙',
  // 饮食
  '🍔', '🍜', '🍕', '🍣', '🍰', '☕', '🧋', '🍺', '🍚', '🥘',
  '🍛', '🍲', '🍢', '🍡', '🥟', '🥪', '🥞', '🍳', '🍞', '🧀',
  '🥗', '🍉', '🍎', '🍌', '🍇', '🍓', '🍑', '🥭', '🍍', '🥝',
  '🍦', '🍩', '🍪', '🍫', '🍿', '🍷', '🍻', '🥂', '🍵', '🥤',
  // 活动与娱乐
  '🎲', '🎯', '🎮', '🎬', '🎵', '🎨', '🏀', '⚽', '🎾', '🏓',
  '🏸', '🎱', '🎳', '🎹', '🎸', '🎤', '🎧', '🎭', '🎪', '🎡',
  '🎢', '🎠', '🎁', '🎈', '🎊', '🎉', '🃏', '🀄', '♟️', '🧩',
  // 出行与地点
  '🏠', '🚗', '🚕', '🚌', '🚆', '✈️', '🚀', '🚲', '🛵', '⛵',
  '🏖️', '🏝️', '🏔️', '⛺', '🏛️', '🏢', '🏥', '🏦', '🏨', '🛍️',
  '🗺️', '🧭', '📍', '🚦', '🌉', '🌃', '🌆', '🌇',
  // 自然与天气
  '🌙', '☀️', '🌈', '🍀', '🌸', '🌻', '🌹', '🌺', '🌿', '🍃',
  '🌊', '🔥', '❄️', '⛅', '🌧️', '⛈️', '🌪️', '⭐', '🌟', '💫',
  '☁️', '🌤️', '🌝', '🌞', '🪐', '🌌',
  // 物品与符号
  '📚', '✏️', '💡', '❤️', '💔', '💚', '💙', '💜', '🧡', '💛',
  '💯', '✅', '❌', '⭕', '🔔', '🔑', '💰', '💎', '⏰', '📅',
  '📱', '💻', '📷', '🔋', '🧧', '🏆', '🥇', '🥈', '🥉', '🎗️',
  // 动物
  '🐶', '🐱', '🐭', '🐹', '🐰', '🦊', '🐻', '🐼', '🐨', '🐯',
  '🦁', '🐮', '🐷', '🐸', '🐵', '🐔', '🐧', '🦆', '🦉', '🐴',
  '🦄', '🐝', '🦋', '🐌', '🐙', '🐳', '🐬', '🐟', '🦕', '🐢',
];

WheelLayer _layer(String title, String emoji, List<String> items, {List<int>? weights}) =>
    WheelLayer(
      title: title,
      emoji: emoji,
      options: [
        for (var i = 0; i < items.length; i++)
          WheelOption(
            label: items[i].replaceFirst(RegExp(r'^\S+\s'), ''),
            emoji: items[i].contains(' ') ? items[i].split(' ').first : '',
            weight: weights == null ? 1 : weights[i % weights.length],
          ),
      ],
    );

/// 内置转盘模板：按 category 分组展示，点击即可复制为用户转盘。
List<WheelTemplate> defaultWheelTemplates() => [
      WheelTemplate(
        name: '今晚吃什么',
        category: '热门',
        emoji: '🍔',
        subtitle: '选择困难症救星',
        tags: const ['美食', '日常'],
        layers: [
          _layer('主食', '🍚', const [
            '🍜 拉面', '🍕 披萨', '🍔 汉堡', '🍣 寿司', '🥘 火锅', '🍛 咖喱饭',
          ]),
        ],
      ),
      WheelTemplate(
        name: '周末去哪儿',
        category: '热门',
        emoji: '🚗',
        subtitle: '把周末交给随机数',
        tags: const ['出行', '周末'],
        layers: [
          _layer('目的地', '📍', const [
            '🏞️ 公园', '🎬 电影院', '🛍️ 商场', '🍵 咖啡馆', '🏛️ 博物馆', '🏠 宅家',
          ]),
        ],
      ),
      WheelTemplate(
        name: '聚餐全流程',
        category: '热门',
        emoji: '🎉',
        subtitle: '三个子转盘依次决定地点、吃什么、谁买单',
        tags: const ['聚会', '多转盘'],
        layers: [
          _layer('去哪儿', '📍', const ['🏠 我家', '🍽️ 餐厅', '🎤 KTV', '🎮 网吧']),
          _layer('吃什么', '🍜', const ['🥘 火锅', '🍢 烧烤', '🍣 日料', '🍲 家常菜']),
          _layer('谁买单', '💰', const ['🙋 我', '👯 猜拳', '🎲 随机', '👑 寿星']),
        ],
      ),
      WheelTemplate(
        name: '早餐吃什么',
        category: '美食',
        emoji: '🥐',
        tags: const ['美食', '早餐'],
        layers: [
          _layer('早餐', '🍳', const [
            '🥪 三明治', '🥣 粥', '🥞 松饼', '🍞 吐司', '🥟 包子', '🍜 米粉',
          ]),
        ],
      ),
      WheelTemplate(
        name: '今天喝什么',
        category: '美食',
        emoji: '🧋',
        tags: const ['美食', '饮品'],
        layers: [
          _layer('饮品', '🥤', const [
            '🧋 奶茶', '☕ 咖啡', '🍵 茶', '🥛 牛奶', '🧃 果汁', '💧 白水',
          ], weights: const [3, 2, 2, 1, 1, 1]),
        ],
      ),
      WheelTemplate(
        name: '看什么电影',
        category: '娱乐',
        emoji: '🎬',
        tags: const ['娱乐', '观影'],
        layers: [
          _layer('类型', '🎭', const [
            '😂 喜剧', '😱 恐怖', '🚀 科幻', '❤️ 爱情', '🕵️ 悬疑', '🎢 动画',
          ]),
        ],
      ),
      WheelTemplate(
        name: '玩什么游戏',
        category: '娱乐',
        emoji: '🎮',
        tags: const ['娱乐', '游戏'],
        layers: [
          _layer('游戏', '🕹️', const [
            '🎮 主机', '📱 手游', '🃏 桌游', '🎲 骰子', '🧩 拼图', '🎯 飞镖',
          ]),
        ],
      ),
      WheelTemplate(
        name: '今晚追哪部剧',
        category: '娱乐',
        emoji: '📺',
        tags: const ['娱乐', '追剧'],
        layers: [
          _layer('剧集', '📺', const [
            '📺 韩剧', '🎌 日剧', '🇬🇧 英剧', '🎬 美剧', '📚 国产剧', '🎥 纪录片',
          ]),
        ],
      ),
      WheelTemplate(
        name: '今天学什么',
        category: '学习',
        emoji: '📚',
        tags: const ['学习', '日常'],
        layers: [
          _layer('科目', '✏️', const [
            '📖 英语', '💻 编程', '📐 数学', '📝 写作', '🧠 记忆', '🎧 听力',
          ]),
        ],
      ),
      WheelTemplate(
        name: '家务分工',
        category: '生活',
        emoji: '🧹',
        tags: const ['生活', '家务'],
        layers: [
          _layer('任务', '🧽', const [
            '🧹 扫地', '🧺 洗衣', '🍽️ 洗碗', '🛒 买菜', '🗑️ 倒垃圾', '🛏️ 整理',
          ]),
        ],
      ),
      WheelTemplate(
        name: '起床还是再睡',
        category: '决策',
        emoji: '⏰',
        tags: const ['决策', '搞笑'],
        layers: [
          _layer('决定', '🎯', const ['☀️ 起床', '😴 再睡 5 分钟', '🧘 先冥想', '🚿 冲个凉']),
        ],
      ),
      WheelTemplate(
        name: '二选一',
        category: '决策',
        emoji: '🤔',
        tags: const ['决策', '通用'],
        layers: [
          _layer('选哪个', '👈', const ['✅ 选项 A', '❌ 选项 B']),
        ],
      ),
    ];
