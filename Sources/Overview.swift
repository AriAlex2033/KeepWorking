import SwiftUI

struct Landscape: View {
    @Environment(\.colorScheme) var scheme
    var body: some View {
        let night = scheme == .dark
        return Canvas { ctx, size in
            let w = size.width, h = size.height
            let scale = min(1, h/255)
            func point(_ x:CGFloat, _ y:CGFloat) -> CGPoint { CGPoint(x:x*w,y:y*h) }
            func circle(_ x:CGFloat,_ y:CGFloat,_ radius:CGFloat,_ color:Color) {
                ctx.fill(Path(ellipseIn:CGRect(x:x*w-radius,y:y*h-radius,width:2*radius,height:2*radius)), with:.color(color))
            }
            circle(0.865,0.28,63*scale,Color(kw:night ? 0xd4e5ff:0xfff8b8).opacity(0.81))
            if night { circle(0.84,0.204,57*scale,Color(kw:0x203c62)) }
            func hill(_ y:CGFloat,_ a:CGFloat,_ b:CGFloat,_ c:CGFloat,_ d:CGFloat,_ col:Int,_ moon:Int) {
                var path = Path()
                path.move(to:point(0,y))
                path.addCurve(to:point(1,d),control1:point(0.37,a),control2:point(0.42,b))
                path.addLine(to:point(1,1)); path.addLine(to:point(0,1))
                path.closeSubpath()
                ctx.fill(path,with:.color(Color(kw:night ? moon:col).opacity(c)))
            }
            hill(0.95,0.86,0.1,0.64,0.75,0xbbe7e5,0x295176)
            hill(0.8,0.5,1.41,0.66,0.4,0x9fdbcd,0x245561)
            hill(0.67,0.24,0.73,0.74,1.26,0xcef2da,0x203e52)
            hill(1.3,0.91,0.8,0.73,0.61,0x8fdeb4,0x236260)
            hill(1.3,0.94,1.45,0.85,0.65,0x7bd78e,0x216454)
            hill(0.78,0.65,0.79,0.64,1.3,0xb3ead2,0x227775)
            if !night {
                for (x,y,r) in [(0.43,0.31,23.0),(0.92,0.18,15.0),(0.25,0.11,12.0)] {
                    var cloud = Path()
                    cloud.move(to:point(x,y))
                    cloud.addCurve(to:point(x+0.12,y),control1:point(x+0.035,y-0.03),control2:point(x+0.1,y-0.12))
                    cloud.closeSubpath()
                    for fraction in [0.27,0.52,0.79] {
                        let radius = (fraction == 0.52 ? r : 0.6*r)*scale
                        cloud.addArc(center:point(x+0.12*fraction,y),radius:radius,startAngle:.degrees(180),endAngle:.degrees(360),clockwise:false)
                        cloud.closeSubpath()
                    }
                    ctx.fill(cloud,with:.color(.white.opacity(0.55)))
                }
            }
            for i in 0..<(h < 135 ? 16 : 36) {
                let x = CGFloat(i*37%97)/97
                let y = CGFloat(i*53%101)/101
                if i>16 && !night || (h < 135 && x < 0.48) { continue }
                circle(x,i<17 ? 0.846+0.15*y : 0.06+y*0.51,CGFloat(i%3)+0.85,Color(kw:0xfffcd8).opacity(0.91))
            }
            for (x,y) in [(0.44,0.39),(0.58,0.09),(0.97,0.31)] {
                let p = point(x,y)
                var star = Path()
                for n in 0..<8 {
                    let a = Double(n)*Double.pi/4, r = (n%2 == 0 ? 9.0:2.6)*scale
                    let q = CGPoint(x:p.x+r*cos(a),y:p.y+r*sin(a))
                    if n == 0 { star.move(to:q) } else { star.addLine(to:q) }
                }
                ctx.fill(star,with:.color(.white.opacity(0.96)))
            }
        }.background(LinearGradient(colors:night ? [Color(kw:0x163638),Color(kw:0x203c62)] : [Color(kw:0xeefdf4),Color(kw:0xdffaf4),Color(kw:0xbae6ff)],startPoint:.topLeading,endPoint:.bottomTrailing))
    }
}

struct Overview: View {
    @EnvironmentObject var w: Workspace
    @EnvironmentObject var p: PowerController
    @EnvironmentObject var fan: CoolingController
    @EnvironmentObject var log: ActivityLog
    @Environment(\.colorScheme) var scheme
    @Environment(\.interfaceMotion) private var motion
    @State private var greeting = false
    @State private var notice = ""
    @State private var noticeID = UUID()
    @State private var edit = false
    var body: some View {
        ScrollView {
            VStack(alignment:.leading,spacing:0) {
                hero
                if p.attention || (p.keepDisplayOn && !p.displayActive) {
                    Button { w.page = .awake } label: { Label(p.detail,systemImage:"exclamationmark.circle.fill").foregroundColor(.orange).padding(.top,12) }.buttonStyle(.plain)
                }
                HStack {
                    Text(tr("实时状态")).font(.system(size:17,weight:.bold))
                    Button { edit.toggle() } label: { Image(systemName:"slider.horizontal.3") }.buttonStyle(.plain).foregroundColor(.secondary)
                        .help(tr("编辑卡片")).popover(isPresented:$edit) { CardPicker() }
                    Spacer()
                    if fan.hasFans { jump("风扇控制",.fans) }
                }.frame(height:56)
                LazyVGrid(columns:Array(repeating:GridItem(.flexible(),spacing:14),count:min(4,shown.count)),spacing:14) {
                    ForEach(shown,id:\.self) { index in
                        MetricCard(index:index)
                    }
                }
                .animation(motion ? InteractionMotion.travel:nil,value:shown)
                HStack {
                    Text(tr("最近动态")).font(.system(size:17,weight:.bold))
                    Spacer()
                    jump("全部记录",.history)
                }.frame(height:56)
                VStack(spacing:0) {
                    if log.recent.isEmpty {
                        Label(tr("暂无记录"),systemImage:"clock").foregroundColor(.secondary).frame(maxWidth:.infinity,minHeight:70)
                    } else {
                        ForEach(Array(log.recent.prefix(3))) { item in
                            if item.id != log.recent.first?.id { Divider() }
                            ActivityRow(item:item)
                        }
                    }
                }.padding(.horizontal,18).surface()
                VentilationNote().padding(.top,14).padding(.bottom,16)
            }.padding(.horizontal,2).padding(.top,1)
        }
    }
    func announce(_ message:String) {
        guard w.options.bubbles, w.options.panda, w.visible else { return }
        let id = UUID()
        noticeID = id
        notice = message
        greeting = true
        DispatchQueue.main.asyncAfter(deadline:.now()+3.2) { if noticeID == id { greeting = false } }
    }
    var shown: [Int] {
        let indices = w.options.cards.filter { ![2,3].contains($0) || fan.speeds.count > $0-2 }
        return indices.isEmpty ? [0,1] : indices
    }
    func jump(_ name:String,_ page:Page) -> some View {
        Button { w.page = page } label: {
            HStack(spacing:5) { Text(tr(name)); Image(systemName:"chevron.right").font(.caption) }
                .foregroundColor(scheme == .dark ? .mint : Color(kw:0x00785f))
        }.buttonStyle(PressFeedback(scale:0.94))
    }
    var hero: some View {
        GeometryReader { proxy in
            ZStack(alignment:.leading) {
                ZStack {
                    Landscape().id(scheme)
                        .transition(motion ? .opacity:.identity)
                }.animation(motion ? .easeInOut(duration:0.34):nil,value:scheme)
                ZStack(alignment:.bottomTrailing) {
                    if w.options.panda {
                        mascot(width:min(proxy.size.width*0.44,390))
                            .transition(motion ? .opacity.combined(with:.offset(y:9)):.identity)
                    }
                }.frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.bottomTrailing)
                    .animation(motion ? InteractionMotion.reveal:nil,value:w.options.panda)
                VStack(alignment:.leading,spacing:6) {
                    HStack(spacing:10) {
                        Circle().fill(p.attention ? Color.orange: p.isEnabled || p.displayActive ? Color.mint:Color.secondary)
                            .frame(width:9,height:9).padding(4).background(Color.teal.opacity(0.15),in:Circle())
                        Text(p.stateTitle).font(.system(size:15,weight:.semibold))
                            .contentTransition(.opacity).animation(motion ? InteractionMotion.tint:nil,value:p.stateTitle)
                    }
                    TimelineView(.periodic(from:.now,by:1)) { t in
                        let elapsed = durationText(p.currentSessionStart,now:t.date)
                        Text(elapsed).font(.system(size:53,weight:.semibold)).monospacedDigit()
                            .changingReading(String(elapsed.dropLast(2)))
                    }.padding(.bottom,11)
                    PowerSwitches()
                }.frame(width:min(max(proxy.size.width*0.394,344),380),alignment:.leading).padding(.leading,30)
            }
        }.frame(height:312)
            .clipShape(RoundedRectangle(cornerRadius:25,style:.continuous))
            .overlay(RoundedRectangle(cornerRadius:25,style:.continuous).stroke(.mint.opacity(0.18)))
    }
    func mascot(width: CGFloat) -> some View {
        Button {
            announce(tr(p.isEnabled ? "你去休息，我继续干！":"准备就绪！"))
        } label: {
            ZStack(alignment:.top) {
                PandaScene(reading:fan.mascot,animate:motion,working:p.isEnabled)
                    .shadow(color:.black.opacity(0.06),radius:6,y:6)
                if greeting && w.options.bubbles {
                    Text(notice).lineLimit(2).minimumScaleFactor(0.7).font(.callout.bold())
                        .padding(.horizontal,13).padding(.vertical,8).background(.regularMaterial,in:Capsule()).offset(y:-23)
                        .transition(motion ? .scale(scale:0.84,anchor:.bottom).combined(with:.opacity):.identity)
                }
            }.frame(width:width).animation(motion ? InteractionMotion.travel:nil,value:greeting)
        }.buttonStyle(.plain).accessibilityLabel(tr("小熊猫"))
            .onChange(of:log.recent.first?.id) { _ in
                guard let latest = log.recent.first else { return }
                if latest.kind == "protection" && latest.issue { announce(tr(latest.title)) }
                else if latest.kind == "power" && p.phase == .off { announce(p.detail) }
            }
            .padding(.trailing,28).padding(.bottom,12).frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.bottomTrailing)
    }
}


struct ActivityRow: View {
    let item: ActivityEntry
    var full = false
    var body: some View {
        HStack(spacing:11) {
            Image(systemName:["lid":"laptopcomputer","display":"sun.max","panel":"display","sleep":"moon","wake":"sunrise","network":"network","fan":"fanblades","recovered":"checkmark.circle","power":"bolt","gap":"questionmark.circle"][item.kind] ?? (item.issue ? "exclamationmark.triangle":"checkmark.circle"))
                .foregroundColor(item.issue ? .orange : .teal).frame(width:18)
            Text(tr(item.title)).fontWeight(.medium).lineLimit(full ? 3:1)
            if full, let context = item.lidContext {
                Text(context).font(.callout).foregroundColor(.secondary)
                    .lineLimit(3).fixedSize(horizontal:false,vertical:true)
            }
            if !item.detail.isEmpty { Text(tr(item.detail)).foregroundColor(.secondary).lineLimit(full ? 3:1) }
            if let n = item.attempt { Text("×\(n)").foregroundColor(.secondary) }
            if let duration = item.duration { Text(LidObservation.interval(duration)).foregroundColor(.secondary).monospacedDigit() }
            Spacer(minLength:4)
            Text(item.date.formatted(date:full ? .numeric:.omitted,time:.standard)).foregroundColor(.secondary).monospacedDigit().fixedSize()
        }.frame(minHeight:40)
    }
}
