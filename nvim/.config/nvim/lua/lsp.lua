vim.lsp.enable({
  'lua_ls',
  'pyright',
  'ruff',
  'rust_analyzer',
})

local x = vim.diagnostic.severity

vim.diagnostic.config({
  virtual_text = { prefix = '' },
  signs = { text = { [x.ERROR] = ' ', [x.WARN] = ' ', [x.INFO] = ' ', [x.HINT] = ' ' } },
  underline = true,
})
