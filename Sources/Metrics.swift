import SwiftUI

struct MetricCard: View {
    @EnvironmentObject var w: Workspace
    @EnvironmentObject var p: PowerController
    @EnvironmentObject var fan: CoolingController
    @EnvironmentObject var log: ActivityLog
    @Environment(\.interfaceMotion) private var motion
    @State private var hovering = false
    let index: Int
    static let names = ["CPU 温度","GPU 温度","左风扇","右风扇","电量","CPU 占用","活跃内存","本次运行","合盖时长","内屏","最近异常","亮屏请求","GPU 占用","即时功耗"]
    static let icons = ["cpu","memorychip","fanblades","fanblades","battery.75","speedometer","memorychip","clock","laptopcomputer","display","exclamationmark.circle","sun.max","gauge","bolt"]
    let palette = [0x00b993,0x498dff,0x9a77f9,0xff8526,0x39b960,0x008fa0,0x4979e1]
    var number: String {
        let n: Double?
        switch index {
        case 0: n = fan.cpuTemperature
        case 1: n = fan.gpuTemperature
        case 2: n = fan.speeds.first.map(Double.init)
        case 3: n = fan.speeds.dropFirst().first.map(Double.init)
        case 4: n = p.snapshot.batteryPercent.map(Double.init)
        case 5,6,12,13: n = w.values[index].last
        case 7: return durationText(p.currentSessionStart)
        case 8: return durationText(p.lidClosedAt)
        case 9: return p.panelStatus
        case 10: return log.recent.first(where:{$0.issue}).map { tr($0.title) } ?? "—"
        default: return tr(p.displayActive ? "已开启":"已关闭")
        }
        guard let n, n.isFinite else { return "—" }
        return n.formatted(.number.precision(.fractionLength((index == 6 || index == 13) ? 1:0)))
    }
    var body: some View {
        let color = Color(kw:palette[index%palette.count])
        return VStack(alignment:.leading,spacing:5) {
            HStack(spacing:7) {
                Group {
                    if index == 2 || index == 3 {
                        LiveFanSymbol(rpm:fan.speeds.indices.contains(index-2) ? fan.speeds[index-2]:nil,color:color)
                    } else { Image(systemName:Self.icons[index]) }
                }.font(.system(size:15)).foregroundColor(color)
                    .scaleEffect(hovering && motion ? 1.12:1)
                Text(tr(Self.names[index])).font(.system(size:13,weight:.medium)).foregroundColor(.secondary)
            }.padding(.horizontal,16).padding(.top,17)
            HStack(alignment:.firstTextBaseline,spacing:4) {
                Text(number).font(.system(size:[9,10,11].contains(index) ? 17 : 26,weight:.semibold)).monospacedDigit().lineLimit(index > 8 ? 2:1).minimumScaleFactor(0.65)
                    .changingReading(index == 2 || index == 3 ? fan.mode.rawValue:p.stateTitle,
                                     enabled:index < 9 || index >= 12)
                if (index<7 || index>11) && number != "—" {
                    Text(["°C","°C","RPM","RPM","%","%","GiB","","","","","","%","W"][index]).font(.system(size:12,weight:.semibold)).foregroundColor(.secondary)
                }
            }.padding(.horizontal,16)
            Spacer(minLength:0)
            Sparkline(samples:w.values[index],color:color).frame(height:39)
        }.frame(maxWidth:.infinity,minHeight:120,maxHeight:120,alignment:.leading)
            .clipShape(RoundedRectangle(cornerRadius:20,style:.continuous)).surface()
            .overlay(RoundedRectangle(cornerRadius:20,style:.continuous)
                .strokeBorder(color.opacity(hovering ? 0.35:0),lineWidth:1))
            .offset(y:motion && hovering ? -2:0)
            .animation(motion ? InteractionMotion.touch:nil,value:hovering)
            .onHover { hovering = $0 }
    }
}

private struct Sparkline: View {
    var samples: [Double]
    var color: Color
    var body: some View {
        Canvas { ctx,size in
            guard samples.count > 1, let low = samples.min(), let high = samples.max() else { return }
            let range = max(1,high-low)
            var line = Path()
            for (n, value) in samples.enumerated() {
                let x = CGFloat(n)*size.width/CGFloat(samples.count-1)
                let y = size.height*0.8 - (value-low)/range*size.height*0.6
                if n == 0 { line.move(to:CGPoint(x:x,y:y)) } else { line.addLine(to:CGPoint(x:x,y:y)) }
            }
            ctx.stroke(line,with:.color(color),style:StrokeStyle(lineWidth:1.6,lineJoin:.round))
            line.addLine(to:CGPoint(x:size.width,y:size.height))
            line.addLine(to:CGPoint(x:0,y:size.height))
            line.closeSubpath()
            ctx.fill(line,with:.linearGradient(Gradient(colors:[color.opacity(0.24),color.opacity(0.02)]),startPoint:.zero,endPoint:CGPoint(x:0,y:size.height)))
        }
    }
}

struct CardPicker: View {
    @EnvironmentObject var w: Workspace
    var body: some View {
        VStack(alignment:.leading,spacing:9) {
            Text(tr("编辑卡片")).font(.headline)
            ForEach(w.options.cards + MetricCard.names.indices.filter{!w.options.cards.contains($0)},id:\.self) { i in
                let order = w.options.cards.firstIndex(of:i)
                HStack {
                    Toggle(tr(MetricCard.names[i]),isOn:Binding(get:{w.options.cards.contains(i)},set:{ on in
                        if on { w.options.cards.append(i) }
                        else if w.options.cards.count>1 { w.options.cards.removeAll{$0==i} }
                    }))
                    Spacer()
                    if let order {
                        Button { w.options.cards.swapAt(order,order-1) } label: { Image(systemName:"chevron.up") }.disabled(order == 0)
                        Button { w.options.cards.swapAt(order,order+1) } label: { Image(systemName:"chevron.down") }.disabled(order >= w.options.cards.count-1)
                    }
                }
            }
        }.frame(width:265).padding()
    }
}
