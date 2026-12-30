import { UIContext } from '@kit.ArkUI';

// 覆盖手机、折叠屏和平板的最长 300 ms 下限，留出一帧余量。
export const PAGE_FADE_MS: number = 320;

// 在 Navigation 层接管转场，避免只给目的页设置 FADE 时底下的 NavBar 仍横移。
// 只改变上层页面的透明度，保留下层内容和滚动位置，返回时反向播放。
@Observed
export class PageFade {
  private route: string = '';
  private opacity: number = 1;

  opacityFor(name: string): number {
    return this.route === name ? this.opacity : 1;
  }

  create(context: UIContext, from: NavContentInfo, to: NavContentInfo,
    operation: NavigationOperation): NavigationAnimatedTransition | undefined {
    const entering = operation === NavigationOperation.PUSH;
    const name = entering ? to.name : from.name;
    if (!name || operation === NavigationOperation.REPLACE) return undefined;

    return {
      transition: (proxy: NavigationTransitionProxy) => {
        this.route = name;
        this.opacity = entering ? 0 : 1;
        context.animateTo({
          duration: PAGE_FADE_MS, curve: Curve.EaseInOut,
          onFinish: () => { proxy.finishTransition(); }
        }, () => { this.opacity = entering ? 1 : 0; });
      },
      onTransitionEnd: () => {
        this.route = '';
        this.opacity = 1;
      }
    };
  }
}
