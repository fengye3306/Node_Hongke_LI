// GitHub Pages 每次发布都会更新 index.html 的 Last-Modified，包括只改笔记的情况。
(function () {
  if (!location.hostname.endsWith('.github.io')) return;
  const published = Date.parse(document.lastModified);
  if (!Number.isFinite(published)) return;
  const revision = String(published);
  const config = window.$docsify;

  // Docsify 自己拼接正文、封面和侧栏的请求参数，不改变用户的笔记链接。
  config.plugins = (config.plugins || []).concat((hook, vm) => {
    const fetchPage = vm.$fetch.bind(vm);
    vm.$fetch = (...args) => {
      vm.route.query.rev = revision;
      return fetchPage(...args);
    };
  });

  // 搜索插件单独请求 Markdown，更新时也要丢弃旧索引。
  const get = Docsify.get;
  Docsify.get = (url, ...args) => get(url.endsWith('.md') ? url + '?rev=' + revision : url, ...args);
  const namespace = location.pathname;
  config.search.namespace = namespace;
  try {
    const key = 'notes.published:' + namespace;
    if (localStorage.getItem(key) !== revision) {
      localStorage.removeItem('docsify.search.expires/' + namespace);
      localStorage.removeItem('docsify.search.index/' + namespace);
      localStorage.setItem(key, revision);
    }
  } catch {
    // 浏览器禁用本地存储时仍可阅读笔记。
  }

  // 刷新时只临时绕过入口缓存，复制链接时仍然使用原来的地址。
  const current = new URL(location.href);
  if (current.searchParams.get('build') === revision) {
    current.searchParams.delete('build');
    history.replaceState(history.state, '', current);
  }

  async function checkForUpdate() {
    if (document.hidden || !navigator.onLine) return;
    try {
      const response = await fetch('./index.html?check=' + Date.now(), {
        method: 'HEAD',
        cache: 'no-store'
      });
      const latest = Date.parse(response.headers.get('Last-Modified'));
      if (response.ok && latest > published) {
        const url = new URL(location.href);
        if (url.searchParams.get('build') === String(latest)) return;
        url.searchParams.set('build', latest);
        location.replace(url);
      }
    } catch {
      // 暂时离线时保留当前页面，下次再检查。
    }
  }

  checkForUpdate();
  setInterval(checkForUpdate, 30000);
  document.addEventListener('visibilitychange', checkForUpdate);
})();
