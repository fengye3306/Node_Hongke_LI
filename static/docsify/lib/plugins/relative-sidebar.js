// Docsify 4.13.1 的 loadNested 会丢掉实际命中的侧栏目录。
// 仅接管侧栏加载，保留 Docsify 的请求缓存、Markdown 渲染和目录高亮。
(function () {
  function relativeSidebar(hook, vm) {
    if (!vm.config.loadSidebar || !vm.config.relativePath) return;

    const { getParentPath } = Docsify.util;
    vm._loadSideAndNav = (path, query, filename, done) => () => {
      function load(dir, prefix) {
        if (!dir) {
          vm._renderSidebar(null);
          done();
          return;
        }

        const url = vm.router.getFile(dir + filename) + query;
        Docsify.get(url, false, vm.config.requestHeaders).then(markdown => {
          if (vm.route.path !== path) return;
          const tokens = marked.lexer(markdown);
          // 每回退一级补一个 ../，只调整相对链接和图片，正文和锚点保持原样。
          marked.walkTokens(tokens, token => {
            if (token.type !== 'link' && token.type !== 'image') return;
            if (!token.href || /^(?:[/?#]|[a-z][\w+.-]*:)/i.test(token.href)) return;
            token.href = prefix + token.href;
          });
          vm._renderSidebar(tokens);
          done();
        }, () => load(getParentPath(dir.slice(0, -1)), prefix + '../'));
      }

      load(getParentPath(path), '');
    };
  }

  const config = window.$docsify;
  config.plugins = (config.plugins || []).concat(relativeSidebar);
})();
