# Rabbit 官网

使用 Hugo 构建的中文产品介绍页，部署到 <https://rabbit.babudiu.com/>。

## 本地预览

在仓库根目录运行（Hugo 0.168.0）：

```sh
hugo server --source website
```

打开终端输出的本地地址。生产构建：

```sh
hugo --source website --gc --minify --panicOnWarning
```

输出目录是 `website/public/`，无需提交。没有 Node.js、外部主题、外部字体或 JavaScript 运行时依赖。

## 内容和素材

- `hugo.toml`：站点地址、描述、下载地址和系统要求。版本号由 `scripts/version.py` 从仓库根目录的 `VERSION` 同步。
- `layouts/home.html`：首页文案和章节。
- `layouts/baseof.html`：导航、页脚与 SEO 元数据。
- `assets/css/main.css`：响应式样式，含键盘焦点和减少动态效果支持。
- `layouts/partials/screenshot.html`：使用 Hugo 自动生成响应式 WebP 截图。

通过 Hugo module mounts 直接复用仓库的 `docs/images/` 和 `Resources/Assets.xcassets/DefaultAppIcon.imageset/`，无需复制素材；因此请在完整仓库中构建。网站内容与 macOS 应用本地化独立维护。

## GitHub Pages

1. 仓库 **Settings → Pages → Build and deployment → Source** 选择 **GitHub Actions**。
2. 将包含根目录 `VERSION` 变更的提交推送到 `main`，`.github/workflows/website.yml` 会构建并部署官网。
3. 仅修改官网、共享图片或部署配置时，可以在 **Actions → Deploy website to GitHub Pages → Run workflow** 中选择 `main` 单独部署，也可以等到下一次版本更新。

在 **Settings → Pages → Custom domain** 中配置 `rabbit.babudiu.com`，将该域名的 CNAME 指向 `iuxt.github.io`。证书签发后启用 **Enforce HTTPS**。生产构建使用 `hugo.toml` 中的 `baseURL`。

部署方式参考 [Hugo 官方 GitHub Pages 文档](https://gohugo.io/host-and-deploy/deploy-to-github-pages/)。
