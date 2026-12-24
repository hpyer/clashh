<script setup>
import AppIcon from './AppIcon.vue';
import { DOCS, REPO_URL, UPSTREAM_REPO_URL } from '../data/content.js';

const columns = [
  {
    title: '项目',
    links: [
      { label: '源码仓库', href: REPO_URL },
      { label: '原项目（LanceC417/clashh）', href: UPSTREAM_REPO_URL },
      { label: '更新说明', href: DOCS.release },
      { label: '内核版本与补丁', href: DOCS.kernel },
    ],
  },
  {
    title: '文档',
    links: [
      { label: '功能与操作指南', href: DOCS.guide },
      { label: '安装指南', href: DOCS.build },
      { label: '架构概览', href: DOCS.architecture },
      { label: 'API 与协议', href: DOCS.protocol },
    ],
  },
  {
    title: '许可',
    links: [
      { label: 'GNU GPL v3.0', href: DOCS.license },
      { label: '第三方组件与修改说明', href: DOCS.notice },
      { label: '隐私政策 / Privacy Policy', href: '/privacy.html' },
    ],
  },
];
</script>

<template>
  <footer class="site-footer on-dark">
    <div class="container">
      <div class="site-footer__top">
        <div class="site-footer__brand">
          <a class="footer-logo" href="#top" aria-label="回到页面顶部">
            <span class="footer-logo__mark">
              <img src="/brand/clashh-logo.png" alt="" width="40" height="40" />
            </span>
            <span class="footer-logo__name latin">ClashH</span>
          </a>
          <p>把流量，握在自己手里。<br />鸿蒙原生的 Clash / mihomo 客户端。</p>
          <a class="footer-repo" :href="REPO_URL" target="_blank" rel="noopener noreferrer">
            <AppIcon name="github" :size="17" />
            github.com/hpyer/clashh
            <AppIcon name="arrow-up-right" :size="14" />
          </a>
        </div>

        <nav class="site-footer__cols" aria-label="页脚导航">
          <div v-for="column in columns" :key="column.title" class="footer-col">
            <h2 class="footer-col__title">{{ column.title }}</h2>
            <ul>
              <li v-for="link in column.links" :key="link.label">
                <a :href="link.href" target="_blank" rel="noopener noreferrer">{{ link.label }}</a>
              </li>
            </ul>
          </div>
        </nav>
      </div>

      <div class="site-footer__wordmark" aria-hidden="true">
        <span class="latin">ClashH</span>
      </div>

      <div class="site-footer__bottom">
        <p class="site-footer__copyright latin">© 2026 Hpyer &amp; ClashH contributors (based on LanceC417/clashh) · GPL-3.0-only</p>
        <p class="site-footer__disclaimer">
          本项目由 Hpyer 基于原作者 LanceC417 的 ClashH 二次开发与维护，与华为、MetaCubeX 无关联；HarmonyOS 是华为公司的商标。本项目只发布源码，不提供代理服务、订阅或现成安装包，请遵守所在地区法律法规。
        </p>
      </div>
    </div>
  </footer>
</template>

<style scoped>
.site-footer {
  position: relative;
  overflow: clip;
  padding: clamp(64px, 8vw, 96px) 0 26px;
  background:
    radial-gradient(48% 58% at 88% 0%, rgba(47, 91, 255, 0.24), transparent 64%),
    linear-gradient(180deg, #061128 0%, #040c1e 100%);
  color: #fff;
}

.site-footer__top {
  display: grid;
  grid-template-columns: minmax(0, 1.05fr) minmax(0, 1.4fr);
  gap: clamp(34px, 6vw, 84px);
  padding-bottom: 46px;
}

.footer-logo {
  display: inline-flex;
  align-items: center;
  gap: 12px;
}

.footer-logo__mark {
  display: grid;
  place-items: center;
  width: 46px;
  height: 46px;
  overflow: hidden;
  border-radius: 15px;
  background: #fff;
  box-shadow: 0 12px 28px -12px rgba(0, 0, 0, 0.55);
}

.footer-logo__mark img {
  width: 40px;
  height: 40px;
  object-fit: contain;
}

.footer-logo__name {
  font-size: 24px;
  font-weight: 800;
  letter-spacing: -0.035em;
}

.site-footer__brand > p {
  margin-top: 20px;
  color: #b7c7e6;
  font-size: 14.5px;
  line-height: 1.9;
}

.footer-repo {
  display: inline-flex;
  align-items: center;
  gap: 7px;
  margin-top: 22px;
  color: #dbe7ff;
  font-family: var(--font-latin);
  font-size: 13px;
  font-weight: 600;
  line-height: 1.5;
  transition: color 0.25s ease;
}

.footer-repo:hover {
  color: #fff;
}

.footer-repo svg:last-child {
  color: #8198c8;
}

.site-footer__cols {
  display: grid;
  grid-template-columns: repeat(3, minmax(0, 1fr));
  gap: 24px;
}

.footer-col__title {
  margin-bottom: 16px;
  color: #8ea5d4;
  font-size: 12px;
  font-weight: 600;
  letter-spacing: 0.04em;
}

.footer-col ul {
  display: grid;
  gap: 11px;
}

.footer-col a {
  color: #d3e0f8;
  font-size: 13.5px;
  line-height: 1.6;
  transition: color 0.25s ease;
}

.footer-col a:hover {
  color: #fff;
  text-decoration: underline;
  text-underline-offset: 4px;
}

.site-footer__wordmark {
  padding-top: 18px;
  overflow: hidden;
  border-top: 1px solid rgba(255, 255, 255, 0.1);
  text-align: center;
}

.site-footer__wordmark span {
  display: block;
  margin-bottom: -0.07em;
  background: linear-gradient(180deg, rgba(169, 203, 255, 0.25) 0%, rgba(47, 91, 255, 0.03) 88%);
  background-clip: text;
  -webkit-background-clip: text;
  color: transparent;
  font-size: clamp(5rem, 22.5vw, 20rem);
  font-weight: 800;
  line-height: 0.86;
  letter-spacing: -0.07em;
  white-space: nowrap;
  user-select: none;
  -webkit-text-stroke: 1px rgba(169, 203, 255, 0.14);
}

.site-footer__bottom {
  display: grid;
  grid-template-columns: auto minmax(0, 1fr);
  gap: 12px 36px;
  align-items: start;
  margin-top: 24px;
  padding-top: 22px;
  border-top: 1px solid rgba(255, 255, 255, 0.1);
}

.site-footer__copyright {
  color: #b7c7e6;
  font-size: 12.5px;
  font-weight: 500;
  line-height: 1.8;
  white-space: nowrap;
}

.site-footer__disclaimer {
  justify-self: end;
  max-width: 760px;
  color: #7f96c2;
  font-size: 12px;
  line-height: 1.85;
  text-align: right;
  text-wrap: balance;
}

@media (max-width: 920px) {
  .site-footer__top {
    grid-template-columns: 1fr;
    gap: 38px;
  }

  .site-footer__bottom {
    grid-template-columns: 1fr;
  }

  .site-footer__disclaimer {
    justify-self: start;
    text-align: left;
  }
}

@media (max-width: 600px) {
  .site-footer {
    padding-top: 58px;
  }

  .site-footer__cols {
    grid-template-columns: repeat(2, minmax(0, 1fr));
    gap: 30px 20px;
  }

  .footer-col:last-child {
    grid-column: 1 / -1;
  }

  .site-footer__wordmark span {
    font-size: clamp(4.0rem, 22vw, 8rem);
  }

  .site-footer__copyright {
    white-space: normal;
  }
}
</style>
