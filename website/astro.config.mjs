// @ts-check
import { defineConfig } from 'astro/config';
import starlight from '@astrojs/starlight';

const site = process.env.POMNI_SITE_URL || 'http://localhost:4321';

export default defineConfig({
  site,
  integrations: [
    starlight({
      title: 'Pomni',
      logo: {
        src: './src/assets/brand/pomni.png',
        alt: '',
      },
      favicon: '/favicon.ico',
      social: [
        { icon: 'github', label: 'GitHub', href: 'https://github.com/dappermint/pomni' },
        { icon: 'discord', label: 'Upstream Discord', href: 'https://discord.gg/yzkXFKPYhR' },
      ],
      editLink: { baseUrl: 'https://github.com/dappermint/pomni/edit/pomni/website/' },
      lastUpdated: true,
      customCss: ['./src/styles/theme.css'],
      head: [
        { tag: 'link', attrs: { rel: 'icon', href: '/favicon.ico', sizes: 'any' } },
        { tag: 'link', attrs: { rel: 'icon', href: '/favicon-32x32.png', sizes: '32x32', type: 'image/png' } },
        { tag: 'link', attrs: { rel: 'icon', href: '/favicon-16x16.png', sizes: '16x16', type: 'image/png' } },
        { tag: 'link', attrs: { rel: 'apple-touch-icon', href: '/apple-touch-icon.png', sizes: '180x180' } },
        { tag: 'link', attrs: { rel: 'mask-icon', href: '/safari-pinned-tab.svg', color: '#6c36ce' } },
        { tag: 'meta', attrs: { name: 'theme-color', content: '#f9f6ff' } },
        { tag: 'meta', attrs: { property: 'og:site_name', content: 'Pomni' } },
        { tag: 'meta', attrs: { property: 'og:image', content: new URL('/og.png', site).href } },
        { tag: 'meta', attrs: { name: 'twitter:card', content: 'summary_large_image' } },
        {
          tag: 'script',
          content:
            'addEventListener("DOMContentLoaded",()=>{for(const t of document.querySelectorAll(".sl-markdown-content table"))if(t.scrollWidth>t.clientWidth)t.tabIndex=0;});',
        },
      ],
      sidebar: [
        { label: 'Getting Started', items: [{ autogenerate: { directory: 'guides' } }, { label: 'Learn the Keys', link: '/playground/' }] },
        { label: 'Features', items: [{ autogenerate: { directory: 'features' } }] },
        { label: 'Configuration', items: [{ autogenerate: { directory: 'config' } }] },
        { label: 'CLI & IPC', items: [{ autogenerate: { directory: 'reference/cli' } }] },
        { label: 'Help', items: [{ autogenerate: { directory: 'help' } }] },
        { label: 'Developers', items: [{ autogenerate: { directory: 'developers' } }] },
      ],
    }),
  ],
});
