/*
 * Worker 三态会话灯（parity #40，句级对齐插件 WorkerSessionDot.tsx）：
 *   running #3b82f6 呼吸（opacity 1↔0.35，1.2s 全循环）/ done #52c41a / idle #c0c4cc。
 * 呼吸 recipe（官方 animateTo 口径，ts-explicit-animation）：onAppear 起
 * animateTo(iterations=-1 + PlayMode.Alternate) 将透明度由 1 翻 0.35 正逆交替无限
 * （半周期 600ms，波形与插件 CSS keyframes 0%/100%=1、50%=0.35 同形）；
 * 切非 running 用官方「duration: 0」配方停掉前序振荡并回满亮
 * （直接赋值只变色、振荡不停）。ArkUI 无 autoreverse 字段。
 * ring 非空 = 灯体 1.5px 环描边（corner 变体；环色随深浅由调用方给）。
 * 自定义组件不能链通用修饰符——corner 偏移/对齐由父容器（Stack/Row）承担；
 * 成员名避开 CustomComponent 基类方法（size/opacity 不可用作属性名）。
 */

@Component
export struct WorkerSessionDot {
  @Prop @Watch('onState') state: string = 'idle';
  dotSize: number = 8;
  ring: string = '';
  @State dotOpacity: number = 1;

  onState(): void {
    if (this.state === 'running') {
      this.startBreath();
    } else {
      this.stopBreath();
    }
  }

  private startBreath(): void {
    this.getUIContext().animateTo({
      duration: 600, curve: Curve.EaseInOut, iterations: -1, playMode: PlayMode.Alternate
    }, (): void => {
      this.dotOpacity = 0.35;
    });
  }

  private stopBreath(): void {
    this.getUIContext().animateTo({ duration: 0 }, (): void => {
      this.dotOpacity = 1;
    });
  }

  private colorOf(): string {
    if (this.state === 'running') {
      return '#3b82f6';
    }
    if (this.state === 'done') {
      return '#52c41a';
    }
    return '#c0c4cc';
  }

  build() {
    Circle()
      .width(this.dotSize)
      .height(this.dotSize)
      .fill(this.colorOf())
      .opacity(this.dotOpacity)
      .stroke(this.ring.length > 0 ? this.ring : Color.Transparent)
      .strokeWidth(this.ring.length > 0 ? 1.5 : 0)
      .onAppear((): void => {
        if (this.state === 'running') {
          this.startBreath();
        }
      })
  }
}
