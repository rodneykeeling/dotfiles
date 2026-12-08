require('nvim-treesitter').install({
  'bash',
  'dockerfile',
  'graphql',
  'javascript',
  'json',
  'lua',
  'python',
  'query',
  'typescript',
  'yaml',
})

-- the main branch has no highlight/indent modules; start treesitter per buffer
-- when a parser exists for the filetype
vim.api.nvim_create_autocmd('FileType', {
  callback = function(args)
    if pcall(vim.treesitter.start, args.buf) then
      vim.bo[args.buf].indentexpr = "v:lua.require'nvim-treesitter'.indentexpr()"
    end
  end,
})
