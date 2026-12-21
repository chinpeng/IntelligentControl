import Foundation

enum Lessons {
    // Each row is one knowledge point. Every item can be answered without options.
    private static let chinese: [(String, [(String, String)])] = [
        ("读一读，想想常见的自然景物。", [("太（ ）升起", "阳"), ("月（ ）弯弯", "亮"), ("白（ ）飘飘", "云")]),
        ("想想数字组成的四字词语。", [("四面（ ）方", "八"), ("五颜（ ）色", "六"), ("七上（ ）下", "八")]),
        ("回忆寓言故事里缺的那个字。", [("守株待（ ）", "兔"), ("画蛇添（ ）", "足"), ("亡羊补（ ）", "牢")]),
        ("回忆描写春天的诗句。", [("春眠不觉晓，____（不写标点）", "处处闻啼鸟"), ("好雨知时节，____（不写标点）", "当春乃发生"), ("碧玉妆成一树高，____（不写标点）", "万条垂下绿丝绦")]),
        ("回忆描写山水的古诗。", [("白日依山尽，____（不写标点）", "黄河入海流"), ("飞流直下三千尺，____（不写标点）", "疑是银河落九天"), ("两岸青山相对出，____（不写标点）", "孤帆一片日边来")]),
        ("想一想成语中的反义词。", [("（ ）入浅出", "深"), ("舍近求（ ）", "远"), ("扬长避（ ）", "短")]),
        ("回忆《论语》中关于学习的句子。", [("学而不思则（ ）", "罔"), ("思而不学则（ ）", "殆"), ("温故而知新，可以为（ ）矣", "师")]),
        ("回想唐诗的作者，填写姓名。", [("《春望》的作者是？", "杜甫"), ("《使至塞上》的作者是？", "王维"), ("《黄鹤楼》的作者是？", "崔颢")]),
        ("回想这句名言出自哪一篇古文。", [("“先天下之忧而忧”出自《（ ）》", "岳阳楼记"), ("“醉翁之意不在酒”出自《（ ）》", "醉翁亭记"), ("“苟全性命于乱世”出自《（ ）》", "出师表")])
    ]

    private static let english: [(String, [(String, String)])] = [
        ("写出表示数字的英文单词。", [("一", "one"), ("二", "two"), ("三", "three")]),
        ("写出表示颜色的英文单词。", [("红色", "red"), ("蓝色", "blue"), ("绿色", "green")]),
        ("写出动物的英文单词（单数）。", [("猫", "cat"), ("狗", "dog"), ("鸭子", "duck")]),
        ("写出表示星期的英文单词。", [("星期一", "Monday"), ("星期三", "Wednesday"), ("星期五", "Friday")]),
        ("注意特殊的复数形式。", [("child 的复数", "children"), ("foot 的复数", "feet"), ("tooth 的复数", "teeth")]),
        ("注意一般过去时中的不规则动词。", [("go 的过去式", "went"), ("see 的过去式", "saw"), ("eat 的过去式", "ate")]),
        ("注意第三人称单数的词尾。", [("She ____ (study) every day.", "studies"), ("He ____ (watch) TV every day.", "watches"), ("Jack ____ (go) to school every day.", "goes")]),
        ("回忆不规则比较级。", [("good 的比较级", "better"), ("bad 的比较级", "worse"), ("little（少量）的比较级", "less")]),
        ("回忆不规则动词的过去分词。", [("write 的过去分词", "written"), ("take 的过去分词", "taken"), ("speak 的过去分词", "spoken")])
    ]

    static func cards(_ grade: Int) -> [Card] {
        guard (1...9).contains(grade) else { return [] }
        func language(_ subject: Subject, _ row: (String, [(String, String)])) -> Card {
            Card(grade: grade, subject: subject, hint: row.0,
                 prompts: row.1.map { Prompt(text: $0.0, answer: $0.1) })
        }
        return [math(grade), language(.chinese, chinese[grade - 1]), language(.english, english[grade - 1])]
    }

    private static func math(_ grade: Int) -> Card {
        let hints = ["先凑十，再加剩下的数。", "想想乘法口诀。", "用乘法口诀反过来验证除法。",
                     "把两位数拆成整十和个位，分别乘。", "分母相同，先把分子相加。",
                     "先求出十分之一，再看有几个十分之一。", "等式两边先减去常数，再除以系数。",
                     "把给定的 x 代入一次函数。", "先开平方，再取正根。"]
        let prompts = (2...9).map { n -> Prompt in
            let a = Int.random(in: 2...9)
            let pair: (String, Int)
            switch grade {
            case 1: pair = ("\(n) + \(a) = ?", n + a)
            case 2: pair = ("\(n) × \(a) = ?", n * a)
            case 3: pair = ("\(n * a) ÷ \(a) = ?", n)
            case 4: pair = ("\(10 + n) × \(a) = ?", (10 + n) * a)
            case 5: pair = ("\(a)/\(a + 1) + \(n * (a + 1) - a)/\(a + 1) = ?（填整数）", n)
            case 6: pair = ("\(n * 10) 的 \(a * 10)% 是多少？", n * a)
            case 7: pair = ("\(a)x + 3 = \(a * n + 3)，x = ?", n)
            case 8: pair = ("y = \(a)x + 5，当 x = \(n) 时，y = ?", n * a + 5)
            default: pair = ("x² = \(n * n)，求正根。", n)
            }
            return Prompt(text: pair.0, answer: String(pair.1))
        }
        return Card(grade: grade, subject: .math, hint: hints[grade - 1], prompts: prompts, numeric: true)
    }
}
