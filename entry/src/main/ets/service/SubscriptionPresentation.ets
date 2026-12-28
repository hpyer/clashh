// 订阅卡片渲染身份与自动检查入口共用同一份规范化策略。
import { Profile, ProfileType } from 'proxy_core';
import { inspectSubscriptionUrl } from './ProfileInput';

export function canAutomaticallyCheck(profile: Profile): boolean {
  const info = inspectSubscriptionUrl(profile.url ?? '');
  return profile.type === ProfileType.Remote && info.valid && info.secure;
}

export function subscriptionRowKey(profile: Profile, hasRescue: boolean = false, cleanupPending: boolean = false): string {
  const quota = profile.extra;
  return JSON.stringify([profile.uid, profile.name, profile.desc ?? '', profile.url ?? '',
    profile.updated ?? 0, profile.pinnedAt ?? 0, profile.autoUpdate === true, profile.lastCheckAt ?? 0,
    profile.lastCheckResult ?? 'never', quota?.upload ?? null, quota?.download ?? null,
    quota?.total ?? null, quota?.expire ?? null, hasRescue, cleanupPending]);
}

/** 仅按手动置顶排序，其余严格保持原列表顺序；切换当前生效配置不再将其置顶。 */
export function sortProfilesForPresentation(profiles: Profile[], _currentUid: string = ''): Profile[] {
  const result = profiles.slice();
  result.sort((a: Profile, b: Profile): number => {
    if (a.uid === b.uid) return 0;
    const ap = a.pinnedAt ?? 0;
    const bp = b.pinnedAt ?? 0;
    if (ap > 0 || bp > 0) return bp - ap;
    return 0;
  });
  return result;
}
