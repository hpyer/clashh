<script setup>
import { ref, computed, watch } from 'vue';
import AppIcon from './AppIcon.vue';
import { DOCS } from '../data/content.js';

const tabs = [
  {
    id: 'home',
    label: '首页',
    icon: 'home',
    ghost: 'Home',
    title: '一眼看清，连上就走。',
    desc: '连接状态、实时速率和本月流量都在同一页；切模式、换节点、测延迟，拇指不用来回找。',
    shots: [
      {
        src: '/previews/home.png',
        label: '首页示意',
        alt: 'ClashH 首页界面：顶部为 ClashH 与示例配置，下方是连接按钮、实时流量、流量统计、规则/全局/直连模式、代理分组与悬浮底部胶囊',
        caption: '首页：连接、实时流量、月度统计、分流模式与节点选择',
      },
    ],
    points: [
      {
        icon: 'activity',
        title: '实时流量，心里有数',
        text: '上行、下行速率分开展示；本次连接用了多少单独累计，不和本月统计混在一起。',
      },
      {
        icon: 'layers',
        title: '本月用了多少，按配置记',
        text: '本机用量按配置分别统计，每月 1 日按设备时间更新；订阅商提供的套餐余额另行显示，不和本机用量混算。',
      },
      {
        icon: 'route',
        title: '三种模式，随手切换',
        text: '规则、全局、直连三个按钮直给；直连只是不走代理节点，不会断开系统 VPN。',
      },
      {
        icon: 'sliders',
        title: '节点自己挑',
        text: '展开分组就能换节点、看延迟，也可以单测或整组测速。',
      },
    ],
  },
  {
    id: 'config',
    label: '配置',
    icon: 'config',
    ghost: 'Config',
    title: '订阅、文件、扫码，怎么方便怎么来。',
    desc: '已有订阅、节点分享链接或本地配置文件都可以尝试导入。相机能扫，相册也能选；导入后点一下配置卡片即可切换。',
    shots: [
      {
        src: '/previews/config.png',
        label: '配置列表',
        alt: 'ClashH 配置列表界面：导入输入框、示例配置与示例订阅，点击卡片切换、当前项蓝色边框',
        caption: '配置列表：点击卡片切换，当前配置蓝色选中态',
      },
      {
        src: '/previews/config-swipe.png',
        label: '左滑操作',
        alt: '配置左滑后的编辑、更新、删除三个操作',
        caption: '左滑配置卡片：编辑、更新、删除',
      },
      {
        src: '/previews/config-detail.png',
        label: '配置详情',
        alt: 'ClashH 配置详情界面：可编辑名称与备注，下方列出类型、文件和更新时间',
        caption: '配置详情：编辑名称、备注与订阅地址，右上角保存',
      },
    ],
    points: [
      {
        icon: 'link',
        title: '已有的配置，不用重新抄',
        text: '订阅地址或节点分享链接、本地 Clash / mihomo YAML 文件，或者用相机、相册扫码。',
      },
      {
        icon: 'layers',
        title: '多份配置，一键切换',
        text: '点击卡片切换，左滑管理或右滑置顶。HTTPS 订阅可单独开启前台检查；更新前保留可恢复副本，遇到失败先尝试还原。',
      },
      {
        icon: 'config',
        title: '名字和备注都能改',
        text: '名称、备注和订阅地址随时可改，点右上角保存；规则和节点仍以配置文件为准。',
      },
    ],
  },
  {
    id: 'tools',
    label: '工具',
    icon: 'tools',
    ghost: 'Tools',
    title: '遇到问题，查得明白。',
    desc: '连接详情、请求记录、日志和 Geo 资源各有入口。日志默认脱敏，把状态说清楚，也把隐私留住。',
    shots: [
      {
        src: '/previews/tools.png',
        label: '工具实景',
        alt: 'ClashH 工具界面：诊断分区包含连接详情、请求记录、日志、资源，应用分区包含设置与关于',
        caption: '工具：诊断、日志脱敏、Geo 资源状态与设置集中在一页',
      },
    ],
    points: [
      {
        icon: 'search',
        title: '连接详情',
        text: '查看系统 VPN 网卡、活跃连接和隧道状态，也能只关掉某一条连接。',
      },
      {
        icon: 'file',
        title: '请求与日志',
        text: '最近的请求走了哪条规则、哪个节点，一查便知；日志分级筛选，默认开启脱敏显示。',
      },
      {
        icon: 'sliders',
        title: '设置集中管理',
        text: '语言、外观、DNS、混合端口和国内直连规则集中管理。支持本地密码加密备份、预览后离线合并或替换。',
      },
    ],
  },
];

const activeTabId = ref('home');
const activeShotIndex = ref(0);
const lightbox = ref(null);
const modalShot = ref(null);

const activeTab = computed(() => tabs.find((tab) => tab.id === activeTabId.value) || tabs[0]);
const activeShot = computed(() => activeTab.value.shots[activeShotIndex.value] || activeTab.value.shots[0]);

watch(activeTabId, () => {
  activeShotIndex.value = 0;
});

function selectTab(id) {
  activeTabId.value = id;
}

function onTabKeydown(event, index) {
  const keys = ['ArrowRight', 'ArrowLeft', 'ArrowDown', 'ArrowUp', 'Home', 'End'];
  if (!keys.includes(event.key)) return;
  event.preventDefault();

  let next = index;
  if (event.key === 'ArrowRight' || event.key === 'ArrowDown') next = (index + 1) % tabs.length;
  if (event.key === 'ArrowLeft' || event.key === 'ArrowUp') next = (index - 1 + tabs.length) % tabs.length;
  if (event.key === 'Home') next = 0;
  if (event.key === 'End') next = tabs.length - 1;

  selectTab(tabs[next].id);
  event.currentTarget.parentElement?.querySelectorAll('[role="tab"]')[next]?.focus();
}

function openLightbox() {
  modalShot.value = activeShot.value;
  lightbox.value?.showModal();
}

function closeLightbox() {
  lightbox.value?.close();
}

function onDialogClick(event) {
  if (event.target === lightbox.value) closeLightbox();
}
</script>

<template>
  <section id="features" class="section features" aria-labelledby="features-title">
    <div class="container">
      <div class="features__head" v-reveal>
        <div>
          <p class="kicker">界面实景</p>
          <h2 id="features-title" class="section-title">三页，刚好够用。</h2>
          <p class="section-lead">
            没有绕来绕去的菜单。连接、配置、排错都在顺手的位置，日常操作几步就能完成。
          </p>
        </div>
        <p class="features__note">
          <AppIcon name="info" :size="15" />
          脱敏界面示意，首页与启动标识已更新；新增操作以当前应用为准
        </p>
      </div>

      <div class="showcase" v-reveal="80">
        <div class="showcase__top">
          <div class="tabs" role="tablist" aria-label="界面示意分类">
            <button
              v-for="(tab, index) in tabs"
              :id="`tab-${tab.id}`"
              :key="tab.id"
              class="tab"
              :class="{ 'is-active': activeTabId === tab.id }"
              type="button"
              role="tab"
              :aria-selected="activeTabId === tab.id"
              aria-controls="features-panel"
              :tabindex="activeTabId === tab.id ? 0 : -1"
              @click="selectTab(tab.id)"
              @keydown="onTabKeydown($event, index)"
            >
              <AppIcon :name="tab.icon" :size="17" />
              <span>{{ tab.label }}</span>
            </button>
          </div>
          <p class="showcase__zoom-hint">
            <AppIcon name="search" :size="15" />
            点击查看界面示意（布局更新中）
          </p>
        </div>

        <div class="showcase__grid">
          <div class="showcase__stage">
            <span class="showcase__word latin" aria-hidden="true">{{ activeTab.ghost }}</span>
            <span class="showcase__halo" aria-hidden="true"></span>

            <button
              class="shot"
              type="button"
              :aria-label="`放大查看截图：${activeShot.caption}`"
              @click="openLightbox"
            >
              <Transition name="shot" mode="out-in">
                <img
                  :key="activeShot.src"
                  :src="activeShot.src"
                  :alt="'历史版本界面示意：' + activeShot.alt"
                  width="964"
                  height="2048"
                  decoding="async"
                />
              </Transition>
            </button>

            <div v-if="activeTab.shots.length > 1" class="shot-switch" role="group" aria-label="切换配置界面截图">
              <button
                v-for="(shot, index) in activeTab.shots"
                :key="shot.src"
                type="button"
                :class="{ 'is-active': activeShotIndex === index }"
                :aria-pressed="activeShotIndex === index"
                @click="activeShotIndex = index"
              >
                {{ shot.label }}
              </button>
            </div>
            <p v-else class="shot-label">{{ activeShot.label }}</p>
          </div>

          <div
            id="features-panel"
            class="showcase__panel"
            role="tabpanel"
            :aria-labelledby="`tab-${activeTab.id}`"
          >
            <Transition name="panel" mode="out-in">
              <div :key="activeTab.id" class="panel-body">
                <h3>{{ activeTab.title }}</h3>
                <p class="panel-body__desc">{{ activeTab.desc }}</p>

                <ul class="feature-list">
                  <li v-for="item in activeTab.points" :key="item.title" class="feature-item">
                    <span class="feature-item__icon" aria-hidden="true">
                      <AppIcon :name="item.icon" :size="19" />
                    </span>
                    <div>
                      <h4>{{ item.title }}</h4>
                      <p>{{ item.text }}</p>
                    </div>
                  </li>
                </ul>

                <div class="panel-body__foot">
                  <a class="text-link" :href="DOCS.guide" target="_blank" rel="noopener noreferrer">
                    完整功能指南
                    <AppIcon name="arrow-up-right" :size="15" />
                  </a>
                  <span>界面示意基于历史版本，标题与设置布局以当前应用为准；不代表真机连通性、性能或兼容性结论</span>
                </div>
              </div>
            </Transition>
          </div>
        </div>
      </div>
    </div>

    <dialog ref="lightbox" class="lightbox" aria-label="界面截图放大预览" @click="onDialogClick">
      <div v-if="modalShot" class="lightbox__panel">
        <button class="lightbox__close" type="button" aria-label="关闭截图预览" @click="closeLightbox">
          <AppIcon name="close" :size="20" />
        </button>
        <img :src="modalShot.src" :alt="'历史版本界面示意：' + modalShot.alt" width="964" height="2048" />
        <p class="lightbox__meta">
          <b>{{ modalShot.label }}</b>
          {{ modalShot.caption }}
        </p>
      </div>
    </dialog>
  </section>
</template>

<style scoped>
.features {
  background:
    radial-gradient(46% 34% at 92% 4%, rgba(127, 172, 255, 0.16), transparent 70%),
    linear-gradient(180deg, #ffffff 0%, #f7faff 100%);
}

.features__head {
  display: flex;
  align-items: flex-end;
  justify-content: space-between;
  gap: 32px;
  margin-bottom: 42px;
}

.features__note {
  display: inline-flex;
  align-items: center;
  gap: 7px;
  flex-shrink: 0;
  padding: 8px 14px;
  border: 1px solid var(--line);
  border-radius: 999px;
  background: rgba(255, 255, 255, 0.78);
  color: var(--muted);
  font-size: 12px;
  font-weight: 500;
  line-height: 1.5;
}

.showcase {
  padding: clamp(16px, 2.2vw, 26px);
  border: 1px solid rgba(255, 255, 255, 0.96);
  border-radius: 40px;
  background: linear-gradient(135deg, #eaf2ff 0%, #f6f9ff 56%, #ecf6ff 100%);
  box-shadow:
    0 44px 90px -56px rgba(20, 50, 120, 0.38),
    inset 0 1px 0 #fff;
}

.showcase__top {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 14px;
  margin-bottom: 18px;
  padding: 0 6px;
}

.tabs {
  display: inline-flex;
  align-items: center;
  gap: 4px;
  padding: 5px;
  border: 1px solid rgba(255, 255, 255, 0.96);
  border-radius: 999px;
  background: rgba(255, 255, 255, 0.72);
  box-shadow: 0 14px 32px -24px rgba(15, 42, 102, 0.35);
}

.tab {
  display: inline-flex;
  align-items: center;
  gap: 7px;
  padding: 10px 22px;
  border-radius: 999px;
  color: var(--ink-2);
  font-size: 14px;
  font-weight: 700;
  line-height: 1.4;
  transition:
    background-color 0.25s ease,
    color 0.25s ease,
    box-shadow 0.25s ease;
}

.tab:hover {
  background: rgba(255, 255, 255, 0.85);
  color: var(--ink);
}

.tab.is-active {
  background: var(--ink);
  color: #fff;
  box-shadow: 0 12px 22px -14px rgba(7, 20, 47, 0.65);
}

.showcase__zoom-hint {
  display: inline-flex;
  align-items: center;
  gap: 6px;
  color: var(--muted);
  font-size: 12px;
  font-weight: 500;
}

.showcase__grid {
  display: grid;
  grid-template-columns: minmax(0, 0.86fr) minmax(0, 1.14fr);
  gap: clamp(18px, 2.8vw, 40px);
  align-items: stretch;
}

.showcase__stage {
  position: relative;
  display: flex;
  align-items: center;
  justify-content: center;
  min-height: 612px;
  padding: 26px 20px 60px;
  overflow: hidden;
  border: 1px solid rgba(255, 255, 255, 0.8);
  border-radius: 30px;
  background:
    radial-gradient(80% 70% at 50% 42%, rgba(255, 255, 255, 0.82), transparent 72%),
    linear-gradient(160deg, #dce9ff 0%, #edf4ff 52%, #e2f3f8 100%);
  isolation: isolate;
}

.showcase__stage::before {
  content: '';
  position: absolute;
  inset: 0;
  z-index: -1;
  background-image: radial-gradient(rgba(47, 91, 255, 0.16) 1px, transparent 1px);
  background-size: 22px 22px;
  opacity: 0.55;
  -webkit-mask-image: linear-gradient(180deg, #000, transparent 62%);
  mask-image: linear-gradient(180deg, #000, transparent 62%);
}

.showcase__word {
  position: absolute;
  left: -8px;
  bottom: -24px;
  z-index: -1;
  color: rgba(47, 91, 255, 0.07);
  font-size: clamp(4.6rem, 7.4vw, 7rem);
  font-weight: 800;
  line-height: 1;
  letter-spacing: -0.06em;
  pointer-events: none;
  user-select: none;
}

.showcase__halo {
  position: absolute;
  left: 50%;
  top: 46%;
  z-index: -1;
  width: 380px;
  height: 380px;
  border-radius: 50%;
  background: radial-gradient(circle, rgba(112, 162, 255, 0.46), rgba(112, 162, 255, 0) 66%);
  transform: translate(-50%, -50%);
  pointer-events: none;
}

.shot {
  display: block;
  width: min(100%, 334px);
  border-radius: 44px;
  cursor: zoom-in;
}

.shot img {
  width: 100%;
  height: auto;
  border-radius: 44px;
  filter: drop-shadow(0 42px 46px rgba(9, 35, 96, 0.38));
  transition: transform 0.4s var(--ease-out);
}

.shot:hover img {
  transform: translateY(-5px) scale(1.015);
}

.shot-switch,
.shot-label {
  position: absolute;
  left: 50%;
  bottom: 18px;
  z-index: 3;
  transform: translateX(-50%);
}

.shot-switch {
  display: inline-flex;
  gap: 2px;
  padding: 4px;
  border: 1px solid #fff;
  border-radius: 999px;
  background: rgba(255, 255, 255, 0.85);
  box-shadow: 0 12px 26px -18px rgba(15, 42, 102, 0.45);
  backdrop-filter: blur(10px);
}

.shot-switch button {
  padding: 6px 15px;
  border-radius: 999px;
  color: var(--muted);
  font-size: 12px;
  font-weight: 700;
  line-height: 1.5;
  white-space: nowrap;
  transition:
    background-color 0.2s ease,
    color 0.2s ease;
}

.shot-switch button:hover {
  color: var(--ink);
}

.shot-switch button.is-active {
  background: var(--blue);
  color: #fff;
}

.shot-label {
  padding: 6px 15px;
  border: 1px solid #fff;
  border-radius: 999px;
  background: rgba(255, 255, 255, 0.86);
  color: var(--ink-2);
  font-size: 12px;
  font-weight: 600;
  line-height: 1.5;
  white-space: nowrap;
  box-shadow: 0 12px 26px -18px rgba(15, 42, 102, 0.45);
  backdrop-filter: blur(10px);
}

.showcase__panel {
  display: flex;
  padding: 18px 12px 12px 0;
}

.panel-body {
  display: flex;
  flex-direction: column;
  width: 100%;
}

.panel-body h3 {
  font-size: clamp(1.55rem, 2.5vw, 2.15rem);
  font-weight: 800;
  line-height: 1.28;
  letter-spacing: -0.03em;
}

.panel-body__desc {
  margin-top: 13px;
  color: var(--ink-2);
  font-size: 15px;
  line-height: 1.85;
}

.feature-list {
  margin-top: 20px;
  border-top: 1px solid var(--line);
}

.feature-item {
  display: flex;
  gap: 14px;
  padding: 15px 0;
  border-bottom: 1px solid var(--line);
}

.feature-item__icon {
  display: grid;
  place-items: center;
  flex-shrink: 0;
  width: 38px;
  height: 38px;
  margin-top: 1px;
  border: 1px solid #fff;
  border-radius: 12px;
  background: rgba(255, 255, 255, 0.78);
  color: var(--blue);
  box-shadow: 0 10px 20px -16px rgba(20, 50, 130, 0.45);
}

.feature-item h4 {
  font-size: 14.5px;
  font-weight: 700;
  line-height: 1.5;
}

.feature-item p {
  margin-top: 3px;
  color: var(--muted);
  font-size: 13px;
  line-height: 1.75;
}

.panel-body__foot {
  display: flex;
  flex-wrap: wrap;
  align-items: center;
  justify-content: space-between;
  gap: 10px 18px;
  margin-top: auto;
  padding-top: 20px;
}

.text-link {
  display: inline-flex;
  align-items: center;
  gap: 4px;
  color: var(--blue-deep);
  font-size: 13.5px;
  font-weight: 700;
  line-height: 1.5;
}

.text-link:hover {
  text-decoration: underline;
  text-underline-offset: 4px;
}

.panel-body__foot > span {
  color: #8490a8;
  font-size: 11.5px;
}

.panel-enter-active,
.panel-leave-active {
  transition:
    opacity 0.24s ease,
    transform 0.3s var(--ease-out);
}

.panel-enter-from {
  opacity: 0;
  transform: translateY(10px);
}

.panel-leave-to {
  opacity: 0;
  transform: translateY(-6px);
}

.shot-enter-active,
.shot-leave-active {
  transition:
    opacity 0.26s ease,
    transform 0.34s var(--ease-out);
}

.shot-enter-from {
  opacity: 0;
  transform: translateY(14px) scale(0.98);
}

.shot-leave-to {
  opacity: 0;
  transform: translateY(-10px) scale(0.98);
}

.lightbox {
  width: min(92vw, 500px);
  max-width: none;
  max-height: 94vh;
  padding: 0;
  overflow: visible;
  border: 0;
  border-radius: 28px;
  background: transparent;
}

.lightbox::backdrop {
  background: rgba(4, 11, 28, 0.74);
  backdrop-filter: blur(8px);
}

.lightbox__panel {
  position: relative;
  display: flex;
  flex-direction: column;
  align-items: center;
  gap: 10px;
  max-height: 94vh;
  padding: 16px 16px 14px;
  border-radius: 28px;
  background: #f1f5fc;
  box-shadow: 0 44px 100px -30px rgba(0, 0, 0, 0.65);
}

.lightbox__panel img {
  width: auto;
  max-width: 100%;
  max-height: calc(94vh - 112px);
  border-radius: 24px;
  object-fit: contain;
}

.lightbox__close {
  position: absolute;
  top: -12px;
  right: -12px;
  z-index: 2;
  display: grid;
  place-items: center;
  width: 42px;
  height: 42px;
  border: 1px solid rgba(255, 255, 255, 0.25);
  border-radius: 50%;
  background: var(--ink);
  color: #fff;
  box-shadow: 0 12px 26px -12px rgba(0, 0, 0, 0.6);
  transition: transform 0.25s var(--ease-out);
}

.lightbox__close:hover {
  transform: rotate(90deg);
}

.lightbox__meta {
  padding: 0 12px;
  color: var(--muted);
  font-size: 12px;
  line-height: 1.55;
  text-align: center;
}

.lightbox__meta b {
  display: block;
  margin-bottom: 2px;
  color: var(--ink);
  font-size: 13px;
}

:global(html:has(.lightbox[open])) {
  overflow: hidden;
}

@media (max-width: 1020px) {
  .features__head {
    align-items: flex-start;
    flex-direction: column;
    gap: 20px;
  }

  .showcase__grid {
    grid-template-columns: 1fr;
  }

  .showcase__stage {
    min-height: 0;
    padding: 28px 20px 64px;
  }

  .shot {
    width: min(100%, 300px);
  }

  .showcase__word {
    font-size: clamp(4.4rem, 14vw, 7rem);
  }

  .showcase__panel {
    padding: 8px 8px 10px;
  }
}

@media (max-width: 720px) {
  .features__head {
    margin-bottom: 30px;
  }

  .features__note {
    font-size: 11.5px;
  }

  .showcase {
    padding: 12px;
    border-radius: 28px;
  }

  .showcase__top {
    flex-wrap: wrap;
    justify-content: center;
    padding: 0;
    margin-bottom: 12px;
  }

  .tabs {
    width: 100%;
  }

  .tab {
    flex: 1;
    justify-content: center;
    padding: 10px 8px;
    font-size: 13.5px;
  }

  .showcase__zoom-hint {
    display: none;
  }

  .showcase__stage {
    padding: 20px 14px 58px;
    border-radius: 22px;
  }

  .shot {
    width: min(100%, 270px);
  }

  .shot img {
    border-radius: 36px;
  }

  .showcase__panel {
    padding: 10px 4px 8px;
  }

  .feature-item {
    padding: 13px 0;
  }

  .panel-body__foot {
    padding-top: 16px;
  }

  .lightbox__close {
    top: -8px;
    right: -6px;
  }
}
</style>
