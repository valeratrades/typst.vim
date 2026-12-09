let s:JobStart = function(has('nvim') ? 'jobstart' : 'job_start')
let s:JobStop  = function(has('nvim') ? 'jobstop'  : 'job_stop')

let s:root = expand('<sfile>:p:h:h')

" the plugin's ftplugin bails on `b:did_ftplugin` when nvim's runtime one ran first, never reaching its init
call typst#options#init()

augroup WatchEmu
    autocmd!
augroup END

let s:jobs = {} " src -> `typst watch` job; outlives its buffer, so a later :Watch of the same file replaces it rather than doubling it

" git-style: `error:` says what broke, each `hint:` what to do about it
function! s:Fail(error, hints) abort
    echohl ErrorMsg | echom 'error: Watch: ' . a:error | echohl None
    for l:hint in a:hints | echom 'hint: ' . l:hint | endfor
endfunction

function! s:Need(cmd, why, hints) abort
    let l:exe = split(a:cmd)[0]
    if executable(l:exe) | return v:true | endif
    call s:Fail(printf('`%s` is not on $PATH, and is needed to %s', l:exe, a:why), a:hints)
    return v:false
endfunction

function! typst#Watch(...) abort
    call s:Watch(a:000, v:true)
endfunction

" mksession persists only capitalized String/Number globals, hence JSON
function! s:Watched() abort
    return json_decode(get(g:, 'TypstWatched', '{}'))
endfunction

function! s:SetWatched(watched) abort
    let g:TypstWatched = json_encode(a:watched)
endfunction

" a session's `typst watch` dies with nvim, its viewer doesn't
function! typst#Resume() abort
    let l:src = expand('%:p')
    let l:watched = s:Watched()
    if !has_key(l:watched, l:src) || has_key(s:jobs, l:src) | return | endif
    let l:pdf = s:OutputPath(l:src, 'pdf')
    if s:ViewerOpen(empty(l:pdf) ? fnamemodify(l:src, ':r') . '.pdf' : l:pdf)
        call s:Watch(l:watched[l:src], v:false)
    else
        call remove(l:watched, l:src)
        call s:SetWatched(l:watched)
    endif
endfunction

" xdg-open exits once it hands off, leaving no handle on the viewer; a pdf viewer keeps the file in its argv
function! s:ViewerOpen(pdf) abort
    for l:args in systemlist('ps -Ao args=')
        if stridx(' ' . l:args . ' ', ' ' . a:pdf . ' ') >= 0 && index(split(l:args), 'watch') < 0 " `typst watch` names the pdf too
            return v:true
        endif
    endfor
    return v:false
endfunction

function! s:Watch(args, open) abort
    let l:src = expand('%:p')
    if empty(l:src) | return s:Fail('buffer has no file on disk', ['write it first: `:w <path>`']) | endif
    if &filetype ==# 'typst'
        if !s:Need(g:typst_cmd, 'compile typst', ['install typst: https://github.com/typst/typst#installation',
            \ 'or point g:typst_cmd at an existing binary']) | return | endif
        let l:plan = s:TypstPlan(a:args, l:src, s:OutputPath(l:src, 'pdf'), a:open)
    elseif &filetype ==# 'markdown'
        let l:pandoc_ok = s:Need(g:typst_pandoc_cmd, 'convert markdown to html', ['install pandoc: https://pandoc.org/installing.html',
            \ 'or point g:typst_pandoc_cmd at an existing binary'])
        let l:opener_ok = s:Need(s:SystemOpener(), 'open the rendered html in your browser',
            \ ['install xdg-utils, and make sure `xdg-mime query default text/html` names your browser'])
        if !(l:pandoc_ok && l:opener_ok) | return | endif
        let l:plan = s:PandocPlan(a:args, l:src, s:OutputPath(l:src, 'html'))
    else
        return s:Fail(printf('filetype `%s` is not supported', &filetype), ['`:Watch` renders typst and markdown buffers only'])
    endif
    call s:StartWatch(l:plan, a:open)
endfunction

function! s:SystemOpener() abort
    return has('win32') ? 'start' : has('mac') ? 'open' : 'xdg-open'
endfunction

function! s:OutputPath(src, ext) abort
    if !g:typst_output_to_tmp | return '' | endif
    let l:home = expand('$HOME')
    let l:rel = a:src =~# '^' . l:home
            \ ? substitute(a:src, '^' . l:home . '/', '', '')
            \ : a:src
    let l:rel = substitute(l:rel, '\.\(typ\|typst\|md\|markdown\)$', '', '')
    let l:out = '/tmp/typst_out/' . l:rel . '.' . a:ext
    call mkdir(fnamemodify(l:out, ':h'), 'p')
    return l:out
endfunction

function! s:TypstPlan(args, src, out, open) abort
    let l:argv = [g:typst_cmd, 'watch'] + a:args + ['--diagnostic-format', 'short']
    let l:git = finddir('.git', fnamemodify(a:src, ':h') . ';')
    if empty(l:git) | let l:git = findfile('.git', fnamemodify(a:src, ':h') . ';') | endif " worktrees have a .git file
    " root-absolute `/x.typ` imports resolve against the repo, as they do under tinymist
    if index(a:args, '--root') < 0 && !empty(l:git)
        let l:argv += ['--root', "'" . fnamemodify(substitute(fnamemodify(l:git, ':p'), '/$', '', ''), ':h') . "'"]
    endif
    if g:typst_html | let l:argv += ['--features', 'html'] | endif
    let l:argv += ["'" . a:src . "'"]
    if !empty(a:out) | let l:argv += ['"' . a:out . '"'] | endif
    if a:open | let l:argv += empty(g:typst_pdf_viewer) ? ['--open'] : ['--open', g:typst_pdf_viewer] | endif
    return {'argv': l:argv, 'native': v:true, 'src': a:src, 'args': a:args}
endfunction

function! s:PandocPlan(args, src, out) abort
    let l:out = empty(a:out) ? fnamemodify(a:src, ':r') . '.html' : a:out
    let l:argv = [g:typst_pandoc_cmd, '--standalone', '--embed-resources', '--mathml',
        \ "--lua-filter='" . s:root . "/pandoc/mermaid.lua'", "--include-in-header='" . s:root . "/pandoc/live.html'"]
        \ + a:args + ["'" . a:src . "'", '-o', "'" . l:out . "'"]
    " cwd: pandoc resolves relative image paths against it
    return {'argv': l:argv, 'native': v:false, 'src': a:src, 'out': l:out, 'cwd': fnamemodify(a:src, ':h')}
endfunction

function! s:JobOpts(src) abort
    let l:OnExit = {job, ... -> get(s:jobs, a:src, v:null) is job ? remove(s:jobs, a:src) : 0}
    return has('nvim')
        \ ? {'on_stderr': 'typst#TypstWatcherCb', 'on_exit': l:OnExit}
        \ : {'err_mode': 'raw', 'err_cb': 'typst#TypstWatcherCb', 'exit_cb': l:OnExit}
endfunction

function! s:Wrap(argv) abort
    let l:cmd = join(a:argv)
    return has('win32') ? 'cmd /s /c "' . l:cmd . '"' : 'sh -c "' . l:cmd . '"'
endfunction

function! s:StopWatch(src) abort
    if has_key(s:jobs, a:src) | call s:JobStop(remove(s:jobs, a:src)) | endif
    autocmd! WatchEmu * <buffer>
endfunction

" `typst watch` recompiles and reloads the viewer on any rewrite, even with identical bytes
function! s:SkipUnchangedWrites() abort
    execute printf('autocmd WatchEmu BufWriteCmd <buffer=%d> ++nested call s:WriteIfModified()', bufnr('%'))
endfunction

function! s:WriteIfModified() abort
    let l:target = expand('<afile>:p')
    if !&modified && l:target ==# expand('%:p') && filereadable(l:target) | return | endif
    " ++nested: the real write below must still fire the user's BufWritePre/Post, but not re-enter here
    execute printf('autocmd! WatchEmu BufWriteCmd <buffer=%d>', bufnr('%'))
    try
        execute 'write' . (v:cmdbang ? '!' : '') . ' ' . fnameescape(l:target)
    finally
        call s:SkipUnchangedWrites()
    endtry
endfunction

" transient one-shot; NOT stored in b:typst_watcher
function! s:RunOnce(plan, open_viewer) abort
    let l:stderr = []
    let l:OnStderr = {_, data, ... -> extend(l:stderr, has('nvim') ? data : split(data, "\n"))}
    let l:OnExit = {_, status, ... -> s:OnceExited(a:plan, a:open_viewer, l:stderr, status)}
    let l:opts = has('nvim')
        \ ? {'cwd': a:plan.cwd, 'on_stderr': l:OnStderr, 'on_exit': l:OnExit}
        \ : {'cwd': a:plan.cwd, 'err_mode': 'raw', 'err_cb': l:OnStderr, 'exit_cb': l:OnExit}
    call s:JobStart(s:Wrap(a:plan.argv), l:opts)
endfunction

" pandoc's stderr isn't `file:line:col`, so quickfix gets it verbatim
function! s:OnceExited(plan, open_viewer, stderr, status) abort
    let l:src = a:plan.src
    let l:lines = filter(copy(a:stderr), '!empty(v:val)')
    call setqflist(map(copy(l:lines), '{"filename": l:src, "text": v:val}'))
    if g:typst_auto_open_quickfix
        execute a:status == 0 ? 'cclose' : 'copen | wincmd p'
    endif
    if a:status != 0
        call s:Fail(printf('rendering %s failed (`%s` exited %d)', fnamemodify(l:src, ':t'), g:typst_pandoc_cmd, a:status),
            \ ['full output: `:copen`'])
        return
    endif
    " polled by live.html: a file:// page can't fetch() itself, but can still load a sibling <script>
    call writefile(['window.__watch_stamp = "' . reltimestr(reltime()) . '"'], a:plan.out . '.stamp.js')
    if a:open_viewer
        call s:JobStart(s:Wrap([s:SystemOpener(), "'" . a:plan.out . "'"]), {})
    endif
endfunction

function! s:StartWatch(plan, open) abort
    call s:StopWatch(a:plan.src)
    if a:plan.native
        let s:jobs[a:plan.src] = s:JobStart(s:Wrap(a:plan.argv), s:JobOpts(a:plan.src))
        let l:watched = s:Watched()
        let l:watched[a:plan.src] = a:plan.args
        call s:SetWatched(l:watched)
    else
        call s:RunOnce(a:plan, a:open)
        execute printf('autocmd WatchEmu BufWritePost <buffer=%d> call s:RunOnce(%s, v:false)',
                     \ bufnr('%'), string(a:plan))
    endif
    if g:typst_watch_skip_unchanged | call s:SkipUnchangedWrites() | endif
    echo a:open ? 'Watch started' : 'Watch resumed'
endfunction

" Callback function for job exit
function! typst#TypstWatcherCb(channel, content, ...)
    let l:errors = []
    let l:lines = a:content
    if !has('nvim')
	let l:lines = split(l:lines, "\n")
    endif
    for l:line in l:lines
        " Probably this match can be done using errorformat.
	" Maybe do something like vim-dispatch.
        let l:match = matchlist(l:line, '\v^([^:]+):(\d+):(\d+):\s*(.+)$')
        if 0 < len(l:match)
            let l:error = {'filename': l:match[1],
                          \'lnum': l:match[2],
                          \'col': l:match[3],
                          \'text': l:match[4]}
            call add(l:errors, l:error)
        endif
    endfor
    call setqflist(l:errors)
    if g:typst_auto_open_quickfix
        execute empty(l:errors) ? 'cclose' : 'copen | wincmd p'
    endif
endfunction

" Below are adapted from preservim/vim-markdown
" They have their own MIT License at https://github.com/preservim/vim-markdown#license
let s:headersRegexp = '^='

" For each level, contains the regexp that matches at that level only.
"
let s:levelRegexpDict = {
    \ 1: '^=[^=]',
    \ 2: '^==[^=]',
    \ 3: '^===[^=]',
    \ 4: '^====[^=]',
    \ 5: '^=====[^=]',
    \ 6: '^======[^=]'
\ }


" Returns the level of the header at the given line.
"
" If there is no header at the given line, returns `0`.
"
function! s:GetLevelOfHeaderAtLine(linenum)
    let l:lines = join(getline(a:linenum, a:linenum + 1), "\n")
    for l:key in keys(s:levelRegexpDict)
        if l:lines =~ get(s:levelRegexpDict, l:key)
            return l:key
        endif
    endfor
    return 0
endfunction

function! s:GetHeaderLineNum(...)
    if a:0 == 0
        let l:l = line('.')
    else
        let l:l = a:1
    endif
    while(l:l > 0)
        if join(getline(l:l, l:l + 1), "\n") =~ s:headersRegexp
            return l:l
        endif
        let l:l -= 1
    endwhile
    return 0
endfunction

function! s:GetHeaderLevel(...)
    if a:0 == 0
        let l:line = line('.')
    else
        let l:line = a:1
    endif
    let l:linenum = s:GetHeaderLineNum(l:line)
    if l:linenum !=# 0
        return s:GetLevelOfHeaderAtLine(l:linenum)
    else
        return 0
    endif
endfunction

function! s:GetHeaderList()
    let l:bufnr = bufnr('%')
    let l:fenced_block = 0
    let l:front_matter = 0
    let l:header_list = []
    let l:vim_markdown_frontmatter = get(g:, 'vim_markdown_frontmatter', 0)
    for i in range(1, line('$'))
        let l:lineraw = getline(i)
        let l:l1 = getline(i+1)
        let l:line = substitute(l:lineraw, '#', "\\\#", 'g')
        if join(getline(i, i + 1), "\n") =~# s:headersRegexp && l:line =~# '^\S'
            let l:is_header = 1
        else
            let l:is_header = 0
        endif
        if l:is_header ==# 1 && l:fenced_block ==# 0 && l:front_matter ==# 0
            if match(l:line, '^#') > -1
                let l:line = substitute(l:line, '\v^#*[ ]*', '', '')
                let l:line = substitute(l:line, '\v[ ]*#*$', '', '')
            endif
            let l:level = s:GetHeaderLevel(i)
            let l:item = {'level': l:level, 'text': l:line, 'lnum': i, 'bufnr': bufnr}
            let l:header_list = l:header_list + [l:item]
        endif
    endfor
    return l:header_list
endfunction

function! typst#Toc(...)
    if a:0 > 0
        let l:window_type = a:1
    else
        let l:window_type = 'vertical'
    endif

    let l:cursor_line = line('.')
    let l:cursor_header = 0
    let l:header_list = s:GetHeaderList()
    let l:indented_header_list = []
    if len(l:header_list) == 0
        echom 'Toc: No headers.'
        return
    endif
    let l:header_max_len = 0
    let l:vim_markdown_toc_autofit = get(g:, 'vim_markdown_toc_autofit', 0)
    for h in l:header_list
        if l:cursor_header == 0
            let l:header_line = h.lnum
            if l:header_line == l:cursor_line
                let l:cursor_header = index(l:header_list, h) + 1
            elseif l:header_line > l:cursor_line
                let l:cursor_header = index(l:header_list, h)
            endif
        endif
        let l:text = repeat('  ', h.level-1) . h.text
        let l:total_len = strdisplaywidth(l:text)
        if l:total_len > l:header_max_len
            let l:header_max_len = l:total_len
        endif
        let l:item = {'lnum': h.lnum, 'text': l:text, 'valid': 1, 'bufnr': h.bufnr, 'col': 1}
        let l:indented_header_list = l:indented_header_list + [l:item]
    endfor

    " Open the TOC buffer in a new window
    let l:orig_winid = win_getid()
    let l:toc_bufnr = bufnr('TOC', 1)
    " execute 'sbuffer ' . l:toc_bufnr
    if a:0 > 0
        if a:1 == 'vertical'
            execute 'vsplit +buffer' . l:toc_bufnr
            if (&columns/2) > l:header_max_len && l:vim_markdown_toc_autofit == 1
                execute 'vertical resize ' . (l:header_max_len + 1 + 3)
            else
                execute 'vertical resize ' . (&columns/2)
            endif
        elseif a:1 == 'tab'
            execute 'tabnew | buffer' . l:toc_bufnr
        else
            execute 'sbuffer ' . l:toc_bufnr
        endif
    else
        execute 'sbuffer ' . l:toc_bufnr
    endif

    setlocal buftype=nofile
    setlocal bufhidden=delete
    call setbufline(l:toc_bufnr, 1, map(copy(l:indented_header_list), 'v:val.text'))
    let b:indented_header_list = l:indented_header_list
    let b:orig_winid = l:orig_winid

    " Define a mapping to jump to the corresponding line in the original file when a line is clicked
    nnoremap <buffer> <silent> <Enter> :call <SID>JumpToHeader()<CR>

    " Move the cursor to the current header in the TOC
    execute 'normal! ' . l:cursor_header . 'G'

endfunction

function! s:JumpToHeader()
    let l:lnum = line('.')
    let l:header_info = b:indented_header_list[l:lnum - 1]
    let l:orig_winid = b:orig_winid
    call win_execute(l:orig_winid, 'buffer ' . l:header_info.bufnr)
    call win_execute(l:orig_winid, 'normal! ' . l:header_info.lnum . 'G')
    if g:typst_auto_close_toc
        bwipeout!
    endif
    call win_gotoid(l:orig_winid)
endfunction

" Detect context for #51
" Detects the inner most syntax group under the cursor by default.
function! typst#synstack(kwargs = {}) abort 
    let l:pos = get(a:kwargs, 'pos', getcurpos()[1:3])
    let l:only_inner = get(a:kwargs, 'only_inner', v:true)
    if mode() ==# 'i'
        let l:pos[1] -= 1
    endif
    call map(l:pos, 'max([v:val, 1])')

    let l:stack = map(synstack(l:pos[0], l:pos[1]), "synIDattr(v:val, 'name')")
    return l:only_inner ? l:stack[-1:] : l:stack
endfunction

function! typst#in_markup(...) abort
    let l:stack = call('typst#synstack', a:000)
    let l:ret = empty(l:stack)
    for l:name in l:stack
        let l:ret = l:ret 
            \ || l:name =~? '^typstMarkup'
            \ || l:name =~? 'Bracket$'
    endfor
    return l:ret
endfunction

function! typst#in_code(...) abort
    let l:ret = v:false
    for l:name in call('typst#synstack', a:000)
        let l:ret = l:ret 
            \ || l:name =~? '^typstCode'
            \ || l:name =~? 'Brace$'
    endfor 
    return l:ret
endfunction

function! typst#in_math(...) abort
    let l:ret = v:false
    for l:name in call('typst#synstack', a:000)
        let l:ret = l:ret 
            \ || l:name =~? '^typstMath'
            \ || l:name =~? 'Dollar$'
    endfor
    return l:ret
endfunction

function! typst#in_comment(...) abort
    let l:ret = v:false
    for l:name in call('typst#synstack', a:000)
        let l:ret = l:ret 
            \ || l:name =~? '^typstComment'
    endfor
    return l:ret
endfunction


function! typst#foldexpr()
    let line = getline(v:lnum)

    " Whenever the user wants to fold nested headers under the parent
    let nested = g:typst_folding

    " Regular headers
    let depth = match(line, '\(^=\+\)\@<=\( .*$\)\@=')

    " Do not fold nested regular headers
    if depth > 1 && !nested
        let depth = 1
    endif

    if depth > 0
        " check syntax, it should be typstMarkupHeading
        let syncode = synstack(v:lnum, 1)
        if len(syncode) > 0 && synIDattr(syncode[0], 'name') ==# 'typstMarkupHeading'
            return ">" . depth
        endif
    endif

    return "="
endfunction
