-- blaze_bossmenu | GNU GPL v3 (see LICENSE) | based on qbx_management by the Qbox Project (see NOTICE.md)
-- blaze_bossmenu client menus. All menus/forms/confirms go through UI.* (client/ui.lua).
-- Boss menu flow forked from qbx_management (Qbox Project, GPL-3.0).
if not Config.enabled then
    exports('openBossMenu', function() end)
    exports('openApplication', function() end)
    exports('openApplicationStatus', function() end)
    return
end

local RES = GetCurrentResourceName()

local function call(name, ...) return lib.callback.await(('%s:%s'):format(RES, name), false, ...) end
local function notify(msg, ntype, title) lib.notify({ title = title or 'Management', description = msg, type = ntype or 'inform' }) end
local function result(ok, msg)
    notify(msg or (ok and 'Done.' or 'That didn\'t work.'), ok and 'success' or 'error')
    return ok
end
local function money(n) return n and ('$' .. tostring(math.floor(n)):reverse():gsub('(%d%d%d)', '%1,'):reverse():gsub('^,', '')) or 'unknown' end
local function short(s, n)
    s = tostring(s or '')
    s = s:gsub('\n', ' ')
    return #s > n and (s:sub(1, n - 1) .. '…') or s
end

local managed = {}  -- ['job:ambulance'] = true   (groups they can manage)
local member = {}   -- ['job:ambulance'] = true   (groups they're in: duty points, wardrobes)
local myGroups = {} -- list from getMyJobs
local isAdmin = false
local dynamicItems = {} -- items other scripts add (AddBossMenuItem / AddGangMenuItem)

local function refreshManaged()
    local d = call('getMyJobs') or { groups = {} }
    managed, member, myGroups, isAdmin = {}, {}, d.groups or {}, d.isAdmin == true
    for _, g in ipairs(myGroups) do managed[g.gtype .. ':' .. g.name] = true end
    for _, k in ipairs(d.member or {}) do member[k] = true end
    if BMC and BMC.updateRadial then BMC.updateRadial(myGroups, isAdmin) end -- "Work" for bosses, "Boss admin" for admins
end
Bridge.onGroupsChanged(refreshManaged)
--- For the debug panel (client/debug.lua): groups you manage, groups you're in, admin
if BMC then BMC.mine = function() return myGroups, member, isAdmin end end

local openGroup -- forward

---------------------------------------------------------------------------
-- Rank picker
---------------------------------------------------------------------------
--- Returns the chosen grade level (only ranks below the manager's limit), or nil.
--- above = only ranks higher than this one (a promotion)
local function pickRank(m, title, above)
    local options = {}
    for _, g in ipairs(m.grades or {}) do
        if g.level < m.limit and (not above or g.level > above) then options[#options + 1] = { value = tostring(g.level), label = ('%s (%d)'):format(g.name, g.level) } end
    end
    if #options == 0 then notify('There is no rank you can give.', 'error') return nil end
    local v = UI.input(title or 'Starting rank', {
        { type = 'select', label = 'Rank', options = options, default = options[1].value, required = true },
    })
    return v and tonumber(v[1]) or nil
end

---------------------------------------------------------------------------
-- Staff
---------------------------------------------------------------------------
local openStaff

local function gradeAfter(grades, level, dir)
    if dir > 0 then
        for _, g in ipairs(grades) do if g.level > level then return g end end
    else
        for i = #grades, 1, -1 do if grades[i].level < level then return grades[i] end end
    end
end

local function openMember(m, data, p)
    local below = p.grade < data.limit
    local up, down = gradeAfter(data.grades, p.grade, 1), gradeAfter(data.grades, p.grade, -1)
    local options = {
        {
            title = 'Promote', icon = 'fa-solid fa-arrow-up',
            description = up and ('To ' .. up.name) or 'Already at the top rank',
            disabled = p.isSelf or not below or not up or up.level >= data.limit,
            onSelect = function()
                if UI.confirm({ header = 'Promote', content = ('Promote %s to %s?'):format(p.name, up.name), type = 'info' }) then
                    result(call('promote', m.gtype, m.name, p.citizenid))
                end
                openStaff(m)
            end,
        },
        {
            title = 'Demote', icon = 'fa-solid fa-arrow-down',
            description = down and ('To ' .. down.name) or 'Already at the lowest rank',
            disabled = p.isSelf or not below or not down,
            onSelect = function()
                if UI.confirm({ header = 'Demote', content = ('Demote %s to %s?'):format(p.name, down.name), type = 'warning' }) then
                    result(call('demote', m.gtype, m.name, p.citizenid))
                end
                openStaff(m)
            end,
        },
    }
    if m.callsigns then
        options[#options + 1] = {
            title = 'Set callsign', icon = 'fa-solid fa-hashtag', description = p.callsign and ('Current: ' .. p.callsign) or 'None set',
            disabled = not p.isSelf and not below,
            onSelect = function()
                local v = UI.input('Callsign · ' .. p.name, {
                    { type = 'input', label = 'Callsign', description = '1-8 letters, numbers or dashes', default = p.callsign, required = true, minLength = 1, maxLength = 8 },
                })
                if v then result(call('setCallsign', m.gtype, m.name, p.citizenid, v[1])) end
                openStaff(m)
            end,
        }
    end
    local FT = Config.features or {}
    if FT.profiles and BMC then
        table.insert(options, 1, { title = 'View profile', icon = 'fa-solid fa-id-badge', arrow = true, description = 'Hours, rank history and record',
            onSelect = function() BMC.openProfile(m.gtype, m.name, p.citizenid, 'blaze_boss_member') end })
    end
    if FT.records then
        options[#options + 1] = { title = 'Give commendation', icon = 'fa-solid fa-award', iconColor = '#3DDC84', disabled = p.isSelf,
            onSelect = function()
                local v = UI.input('Commend ' .. p.name, { { type = 'textarea', label = 'What did they do well?', required = true, minLength = 3, maxLength = 300 } })
                if v then result(call('addRecord', m.gtype, m.name, p.citizenid, 'commend', v[1])) end
                openStaff(m)
            end }
        options[#options + 1] = { title = 'Write-up', icon = 'fa-solid fa-triangle-exclamation', iconColor = '#F0A93B', disabled = p.isSelf or not below,
            onSelect = function()
                local v = UI.input('Write-up · ' .. p.name, { { type = 'textarea', label = 'What happened?', required = true, minLength = 3, maxLength = 300 } })
                if v and UI.confirm({ header = 'Write-up', content = ('Add a write-up to %s\'s record? They will be told.'):format(p.name), type = 'warning', confirm = 'Add write-up' }) then
                    result(call('addRecord', m.gtype, m.name, p.citizenid, 'warning', v[1]))
                end
                openStaff(m)
            end }
    end
    if FT.employeeOfWeek then
        options[#options + 1] = { title = p.eotw and 'Employee of the Week (this week)' or 'Make Employee of the Week', icon = 'fa-solid fa-star', iconColor = '#F5C542',
            disabled = p.isSelf or p.eotw == true, description = 'Announced to the whole department',
            onSelect = function()
                local v = UI.input('Employee of the Week · ' .. p.name, { { type = 'input', label = 'Why? (optional)', maxLength = 200 } })
                if v then result(call('setEmployeeOfWeek', m.gtype, m.name, p.citizenid, v[1] or '')) end
                openStaff(m)
            end }
    end
    if m.funds and Config.funds.bonuses then
        options[#options + 1] = { title = 'Give bonus', icon = 'fa-solid fa-gift', iconColor = '#3DDC84', disabled = p.isSelf or not p.online,
            description = p.online and ('Paid into their bank from %s funds'):format(m.label) or 'They must be online',
            onSelect = function()
                local v = UI.input('Bonus · ' .. p.name, {
                    { type = 'number', label = ('Amount (max $%d)'):format(Config.funds.maxBonus or 5000), required = true, min = 1, max = Config.funds.maxBonus or 5000 },
                    { type = 'input', label = 'Reason', required = true, minLength = 1, maxLength = 100 },
                })
                if v and v[1] and UI.confirm({ header = 'Give bonus', content = ('Pay %s a $%d bonus?'):format(p.name, math.floor(v[1])), type = 'info', confirm = 'Pay' }) then
                    result(call('bonus', m.gtype, m.name, 'one', p.citizenid, math.floor(v[1]), v[2]))
                end
                openStaff(m)
            end }
    end
    options[#options + 1] = {
        title = m.gtype == 'gang' and 'Kick from gang' or 'Fire', icon = 'fa-solid fa-user-slash', iconColor = '#E5484D',
        disabled = p.isSelf or not below,
        onSelect = function()
            if UI.confirm({ header = m.gtype == 'gang' and 'Kick member' or 'Fire employee', content = ('Remove %s from %s?'):format(p.name, m.label),
                    type = 'error', callout = 'This removes them from the ' .. (m.gtype == 'gang' and 'gang.' or 'job.'), confirm = 'Remove' }) then
                result(call('fire', m.gtype, m.name, p.citizenid))
            end
            openStaff(m)
        end,
    }
    UI.registerMenu({ id = 'blaze_boss_member', title = p.name, menu = 'blaze_boss_staff', options = options })
    UI.showMenu('blaze_boss_member')
end

openStaff = function(m)
    local data = call('getStaff', m.gtype, m.name)
    if not data then return notify('You are not a manager here.', 'error') end
    local options = {}
    for _, p in ipairs(data.members) do
        local status = p.online and (p.onduty and 'On duty' or 'Off duty') or 'Offline'
        if m.gtype == 'gang' then status = p.online and 'Online' or 'Offline' end
        local parts = { p.gradeName }
        if p.callsign then parts[#parts + 1] = p.callsign end
        parts[#parts + 1] = status
        -- badges
        if p.probationDays then parts[#parts + 1] = ('Probation %dd'):format(p.probationDays) end
        if p.inactive then parts[#parts + 1] = 'Inactive' end
        if p.readyForPromotion then parts[#parts + 1] = 'Ready for promotion' end
        local meta = {}
        if p.hours or p.lastCheckin then
            meta[#meta + 1] = { label = 'Status', value = status }
            meta[#meta + 1] = { label = 'Hours (last ' .. ((Config.activity and Config.activity.keepDays) or 31) .. ' days)', value = tostring(p.hours or 0) }
            meta[#meta + 1] = { label = 'Last check-in', value = p.lastCheckin or 'N/A' }
        end
        if p.hiredAt then meta[#meta + 1] = { label = 'Hired', value = p.hiredAt } end
        if #meta == 0 then meta = nil end
        options[#options + 1] = {
            title = p.name .. (p.isSelf and ' (you)' or ''),
            description = table.concat(parts, ' · '),
            icon = p.readyForPromotion and 'fa-solid fa-arrow-up-right-dots' or (p.inactive and 'fa-solid fa-user-clock' or 'fa-solid fa-user'),
            iconColor = p.online and (p.onduty and '#3DDC84' or '#F0A93B') or '#8F99A5',
            metadata = meta, arrow = true,
            onSelect = function() openMember(m, data, p) end,
        }
    end
    if #options == 0 then options[1] = { title = 'Nobody here yet', readOnly = true } end
    UI.registerMenu({ id = 'blaze_boss_staff', title = (m.gtype == 'gang' and 'Members' or 'Staff') .. ' · ' .. m.label, menu = 'blaze_boss_main', options = options })
    UI.showMenu('blaze_boss_staff')
end

---------------------------------------------------------------------------
-- Hire
---------------------------------------------------------------------------
local function doHire(m, target, name)
    local grade = pickRank(m, 'Hire ' .. (name or ('ID ' .. target)))
    if not grade then return end
    if Config.hireConsent then
        notify((Config.contract or {}).enabled and 'Contract sent. Waiting for them to read and sign it…' or 'Waiting for them to accept the offer…', 'inform')
    end
    result(call('hire', m.gtype, m.name, target, grade))
end

local function openHire(m)
    local players = call('getNearbyPlayers', m.gtype, m.name) or {}
    local options = {
        {
            title = 'Hire by server ID', icon = 'fa-solid fa-id-card',
            description = ('They must be within %sm of you'):format(Config.hireDistance or 5.0),
            onSelect = function()
                local v = UI.input('Hire by server ID', { { type = 'number', label = 'Server ID', required = true, min = 1 } })
                if v and v[1] then doHire(m, math.floor(v[1])) end
            end,
        },
    }
    for _, p in ipairs(players) do
        options[#options + 1] = {
            title = p.name, description = 'ID ' .. p.src, icon = 'fa-solid fa-user-plus',
            onSelect = function() doHire(m, p.src, p.name) end,
        }
    end
    if #players == 0 then options[#options + 1] = { title = 'Nobody nearby', description = 'Stand close to the person you want to hire', readOnly = true } end
    UI.registerMenu({ id = 'blaze_boss_hire', title = 'Hire · ' .. m.label, menu = 'blaze_boss_main', options = options })
    UI.showMenu('blaze_boss_hire')
end

---------------------------------------------------------------------------
-- Application form helpers (shared by the applicant form, preview and editor)
---------------------------------------------------------------------------
local FRIENDLY = { input = 'Short answer', textarea = 'Long answer', number = 'Number', select = 'Dropdown', checkbox = 'Checkbox' }
local TYPE_ORDER = { 'input', 'textarea', 'number', 'select', 'checkbox' }

--- Turn saved questions into UI.input fields. defaults = previous answers by index.
local function buildFields(questions, defaults)
    defaults = defaults or {}
    local fields = {}
    for i, q in ipairs(questions) do
        local f = { type = q.type, label = q.label, required = q.required, default = defaults[i] }
        if q.type == 'input' then
            f.minLength, f.maxLength = q.min, q.max or 200
        elseif q.type == 'textarea' then
            f.minLength, f.maxLength = q.min, q.max or 1000
            if q.min then f.description = ('At least %d characters'):format(q.min) end
        elseif q.type == 'number' then
            f.min, f.max = q.min, q.max
        elseif q.type == 'select' then
            f.options = {}
            for _, o in ipairs(q.options or {}) do f.options[#f.options + 1] = { value = o, label = o } end
        elseif q.type == 'checkbox' then
            f.checked = defaults[i] == true
            f.default = nil
        end
        fields[i] = f
    end
    return fields
end

local function answerText(a)
    if a.type == 'checkbox' then return a.answer and 'Yes' or 'No' end
    if a.answer == nil or a.answer == '' then return '—' end
    return tostring(a.answer)
end

---------------------------------------------------------------------------
-- Form editor
---------------------------------------------------------------------------
local openApps

local function questionDialog(existing)
    local typeOptions = {}
    for _, t in ipairs(TYPE_ORDER) do typeOptions[#typeOptions + 1] = { value = t, label = FRIENDLY[t] } end
    local v = UI.input(existing and 'Edit question' or 'Add question', {
        { type = 'input', label = 'Question text', required = true, minLength = 1, maxLength = 100, default = existing and existing.label },
        { type = 'select', label = 'Type', options = typeOptions, required = true, default = existing and existing.type or 'input' },
        { type = 'checkbox', label = 'Required', checked = existing == nil or existing.required == true },
    })
    if not v or not v[1] or not v[2] then return nil end
    local q = { label = v[1], type = v[2], required = v[3] == true }
    local keep = existing and existing.type == q.type and existing or {}

    if q.type == 'input' or q.type == 'textarea' then
        local w = UI.input('Answer length (optional)', {
            { type = 'number', label = 'Minimum length', min = 0, max = 1000, default = keep.min },
            { type = 'number', label = 'Maximum length', min = 1, max = 1000, default = keep.max },
        })
        if not w then return nil end
        q.min, q.max = w[1], w[2]
        if q.min and q.max and q.min > q.max then notify('Minimum can\'t be more than maximum.', 'error') return nil end
    elseif q.type == 'number' then
        local w = UI.input('Allowed numbers (optional)', {
            { type = 'number', label = 'Minimum', default = keep.min },
            { type = 'number', label = 'Maximum', default = keep.max },
        })
        if not w then return nil end
        q.min, q.max = w[1], w[2]
        if q.min and q.max and q.min > q.max then notify('Minimum can\'t be more than maximum.', 'error') return nil end
    elseif q.type == 'select' then
        local text = keep.options and table.concat(keep.options, '\n') or nil
        while true do
            local w = UI.input('Dropdown options', {
                { type = 'textarea', label = 'Options', description = 'One per line, 2-10 options, up to 50 characters each', required = true, default = text },
            })
            if not w then return nil end
            text = w[1]
            local opts, bad = {}, nil
            for line in tostring(text):gmatch('[^\n]+') do
                line = line:gsub('^%s+', ''):gsub('%s+$', '')
                if #line > 0 then
                    if #line > 50 then bad = ('"%s" is longer than 50 characters.'):format(short(line, 20)) end
                    opts[#opts + 1] = line
                end
            end
            if not bad and (#opts < 2 or #opts > 10) then bad = 'Enter 2 to 10 options.' end
            if not bad then q.options = opts break end
            notify(bad, 'error')
        end
    end
    return q
end

--- key = application type (nil = Hiring)
local function openFormEditor(m, key)
    local form = call('getForm', m.name, key)
    if not form then return notify('Applications are off for this job.', 'error') end
    local draft = { intro = form.intro or '', questions = lib.table.deepclone(form.questions or {}) }
    -- 'EMS' or 'EMS Command' (when the job has more than one application)
    local what = m.label .. (form.typeLabel and (' ' .. form.typeLabel) or '')
    local dirty = false
    local max = form.maxQuestions or 15
    local show

    local function leave(after)
        CreateThread(function()
            if dirty and not UI.confirm({ header = 'Discard changes?', content = 'You have unsaved changes to this form. Discard them?', type = 'warning', confirm = 'Discard', cancel = 'Keep editing' }) then
                return show()
            end
            if after then after() end
        end)
    end

    local function openQuestion(i)
        local q = draft.questions[i]
        UI.registerMenu({
            id = 'blaze_boss_form_q', title = ('%d. %s'):format(i, short(q.label, 40)), menu = 'blaze_boss_form',
            options = {
                { title = 'Edit', icon = 'fa-solid fa-pen', onSelect = function()
                    local nq = questionDialog(q)
                    if nq then draft.questions[i] = nq dirty = true end
                    show()
                end },
                { title = 'Move up', icon = 'fa-solid fa-arrow-up', disabled = i == 1, onSelect = function()
                    draft.questions[i], draft.questions[i - 1] = draft.questions[i - 1], draft.questions[i]
                    dirty = true
                    show()
                end },
                { title = 'Move down', icon = 'fa-solid fa-arrow-down', disabled = i == #draft.questions, onSelect = function()
                    draft.questions[i], draft.questions[i + 1] = draft.questions[i + 1], draft.questions[i]
                    dirty = true
                    show()
                end },
                { title = 'Delete', icon = 'fa-solid fa-trash', iconColor = '#E5484D', disabled = #draft.questions <= 1, onSelect = function()
                    if UI.confirm({ header = 'Delete question', content = ('Delete "%s"?'):format(q.label), type = 'error', confirm = 'Delete' }) then
                        table.remove(draft.questions, i)
                        dirty = true
                    end
                    show()
                end },
            },
        })
        UI.showMenu('blaze_boss_form_q')
    end

    show = function()
        local options = {
            { title = 'Back to applications', icon = 'fa-solid fa-angle-left', onSelect = function() leave(function() openApps(m) end) end },
            { title = 'Add question', icon = 'fa-solid fa-plus', disabled = #draft.questions >= max,
              description = ('%d of %d questions'):format(#draft.questions, max), onSelect = function()
                local q = questionDialog(nil)
                if q then draft.questions[#draft.questions + 1] = q dirty = true end
                show()
            end },
            { title = 'Edit intro text', icon = 'fa-solid fa-align-left', description = short(draft.intro ~= '' and draft.intro or 'No intro', 60), onSelect = function()
                local v = UI.input('Intro text', { { type = 'textarea', label = 'Shown before the form (max 500 characters)', default = draft.intro, maxLength = 500 } })
                if v then draft.intro = v[1] or '' dirty = true end
                show()
            end },
            { title = 'Preview form', icon = 'fa-solid fa-eye', description = 'Shows the exact applicant form. Nothing is sent.', onSelect = function()
                UI.confirm({ header = 'Apply for ' .. what, content = (draft.intro ~= '' and draft.intro or 'No intro text.') .. '\n\nYour name is taken from your character automatically.', type = 'info', confirm = 'Continue' })
                UI.input('Preview · ' .. what, buildFields(draft.questions), { submitText = 'Preview only' })
                notify('Preview only. Nothing was sent.', 'inform')
                show()
            end },
            { title = 'Save form', icon = 'fa-solid fa-floppy-disk', description = dirty and 'You have unsaved changes' or 'No changes', disabled = not dirty, onSelect = function()
                if UI.confirm({ header = 'Save form', content = 'Save this form? New applicants will see it. Applications already sent keep their own questions and answers.', type = 'info', confirm = 'Save' }) then
                    if result(call('saveForm', m.name, draft, form.type)) then dirty = false end
                end
                show()
            end },
            { title = 'Reset to default', icon = 'fa-solid fa-rotate-left', description = form.custom and 'Go back to the form in config.lua' or 'Already using the default form', onSelect = function()
                if UI.confirm({ header = 'Reset form', content = 'Delete the saved form for ' .. what .. ' and use the default from config.lua?', type = 'warning', confirm = 'Reset' }) then
                    if result(call('resetForm', m.name, form.type)) then dirty = false return openFormEditor(m, key) end
                end
                show()
            end },
        }
        for i, q in ipairs(draft.questions) do
            options[#options + 1] = {
                title = ('%d. %s'):format(i, q.label), icon = 'fa-solid fa-circle-question', arrow = true,
                description = FRIENDLY[q.type] .. (q.required and ' · Required' or ' · Optional'),
                onSelect = function() openQuestion(i) end,
            }
        end
        UI.registerMenu({ id = 'blaze_boss_form', title = 'Edit form · ' .. what .. (dirty and ' *' or ''), options = options,
            onExit = function() if dirty then leave() end end })
        UI.showMenu('blaze_boss_form')
    end
    show()
end

---------------------------------------------------------------------------
-- Applications (managers)
---------------------------------------------------------------------------
--- The Applications menu's filters, in order: key (server filter / status), title, short description, icon, colour
local FILTERS = {
    { key = 'all',       title = 'All applications',  tip = 'Every application',          icon = 'fa-solid fa-layer-group', color = '#8F99A5' },
    { key = 'new',       title = 'To review',         tip = 'Waiting for a review',       icon = 'fa-solid fa-clock',       color = '#F0A93B' },
    { key = 'interview', title = 'Pending interview', tip = 'Invited, not decided yet',   icon = 'fa-solid fa-comments',    color = '#5AA9FF' },
    { key = 'training',  title = 'Needs training',    tip = 'Passed the interview, training before hire', icon = 'fa-solid fa-graduation-cap', color = '#A78BFA' },
    { key = 'accepted',  title = 'Accepted',          tip = 'Accepted applicants',        icon = 'fa-solid fa-check',       color = '#3DDC84' },
    { key = 'denied',    title = 'Denied',            tip = 'Denied applications',        icon = 'fa-solid fa-xmark',       color = '#E5484D' },
    { key = 'withdrawn', title = 'Withdrawn',         tip = 'Withdrawn by the applicant', icon = 'fa-solid fa-rotate-left', color = '#8F99A5', hideEmpty = true },
}
local FILTER_BY = {}
for _, f in ipairs(FILTERS) do FILTER_BY[f.key] = f end
local STATUS_LABEL = { new = 'To review', interview = 'Pending interview', training = 'Needs training', accepted = 'Accepted', denied = 'Denied', withdrawn = 'Withdrawn' }
local STATUS_ICON = { new = 'fa-solid fa-envelope', interview = 'fa-solid fa-comments', training = 'fa-solid fa-graduation-cap', accepted = 'fa-solid fa-check', denied = 'fa-solid fa-xmark', withdrawn = 'fa-solid fa-rotate-left' }

--- A disabled label row that splits a menu into sections (APPLICANT, ACTIONS, ...)
local function section(title, hint)
    return { title = title, description = hint, disabled = true }
end

--- "12m ago", "3h ago", "yesterday", "4d ago" from minutes
local function ago(mins)
    mins = tonumber(mins)
    if not mins then return '?' end
    if mins < 1 then return 'just now' end
    if mins < 60 then return ('%dm ago'):format(mins) end
    if mins < 1440 then return ('%dh ago'):format(mins // 60) end
    if mins < 2880 then return 'yesterday' end
    return ('%dd ago'):format(mins // 1440)
end

--- Message dialog with optional ready-made replies (Config.applications.quickReplies[kind]).
--- Returns the text, or nil if cancelled.
local function messageDialog(title, label, kind, default)
    local replies = (Config.applications.quickReplies or {})[kind] or {}
    if #replies == 0 then
        local v = UI.input(title, { { type = 'textarea', label = label, required = true, minLength = 1, maxLength = 300, default = default } })
        return v and v[1] or nil
    end
    local opts = { { value = 'own', label = 'Write my own (below)' } }
    for i, r in ipairs(replies) do opts[#opts + 1] = { value = tostring(i), label = short(r, 60) } end
    while true do
        local v = UI.input(title, {
            { type = 'select', label = 'Quick reply', options = opts, default = 'own' },
            { type = 'textarea', label = label, maxLength = 300, default = default },
        })
        if not v then return nil end
        if v[2] and v[2] ~= '' then return v[2] end
        local i = tonumber(v[1])
        if i and replies[i] then return replies[i] end
        notify('Pick a quick reply or write a message.', 'error')
    end
end

local function openApp(m, id, filter)
    local a = call('getApplication', m.name, id)
    if not a then return notify('Application not found.', 'error') end
    local decided = a.status == 'accepted' or a.status == 'denied' or a.status == 'withdrawn'
    -- back to the list (same filter), or after an action to the applicant's new status so the result shows right away
    local back = function(newFilter)
        local again = call('getMenu', m.gtype, m.name, m.asAdmin) or m
        again.fromReview, again.typeFilter = m.fromReview, m.typeFilter
        openApps(again, newFilter or filter)
    end
    -- reopen this applicant; the list behind it is rebuilt too, so its back arrow shows fresh votes / counts
    local reopen = function()
        openApps(m, filter, true)
        openApp(m, id, filter)
    end
    local f = FILTER_BY[a.status] or {}

    -- the fixed fields (age / phone / email) go into the applicant header; the rest are the answers
    local age, contact, answers = nil, {}, {}
    for _, ans in ipairs(a.answers or {}) do
        if ans.contact then
            if ans.label == 'Age' then age = ans.answer
            else contact[#contact + 1] = { label = ans.label, value = tostring(ans.answer) } end
        else
            answers[#answers + 1] = ans
        end
    end
    local statusLine = (STATUS_LABEL[a.status] or a.statusLabel or a.status)
    if a.reviewed_by then statusLine = statusLine .. ' · by ' .. a.reviewed_by end
    statusLine = statusLine .. ' · sent ' .. ago(a.mins)
    if a.typeLabel then statusLine = a.typeLabel .. ' · ' .. statusLine end
    local meta = { { label = 'Applied for', value = m.label .. (a.typeLabel and (' · ' .. a.typeLabel) or '') }, { label = 'Sent', value = a.created or '?' } }
    local promote = a.onAccept == 'promote'
    if promote then
        local rankName
        for _, g in ipairs(m.grades or {}) do if g.level == a.memberGrade then rankName = g.name end end
        meta[#meta + 1] = { label = 'Rank now', value = a.memberGrade and (rankName or tostring(a.memberGrade)) or 'No longer works here' }
    end
    for _, c in ipairs(contact) do meta[#meta + 1] = c end
    if a.interview_msg then meta[#meta + 1] = { label = 'Interview', value = a.interview_msg } end
    if a.training_msg then meta[#meta + 1] = { label = 'Training', value = a.training_msg } end
    if a.deny_reason then meta[#meta + 1] = { label = 'Deny reason', value = a.deny_reason } end

    local options = {
        section('APPLICANT'),
        { title = age and ('%s · %s'):format(a.name, age) or a.name, description = statusLine, readOnly = true,
          icon = STATUS_ICON[a.status] or 'fa-solid fa-file', iconColor = f.color, metadata = meta },
        section('ACTIONS'),
    }

    -- actions first, right under the applicant
    if decided then
        options[#options + 1] = { title = 'Decided', description = 'This application is closed', icon = 'fa-solid fa-lock', iconColor = UI.color.grey, readOnly = true }
    else
        local invited = a.status == 'interview'
        if a.status ~= 'training' then options[#options + 1] = { title = invited and 'Edit interview invite' or 'Invite to interview',
            description = invited and short(a.interview_msg, 50) or 'Send a time and place', icon = 'fa-solid fa-comments', iconColor = UI.color.blue, onSelect = function()
            local msg = messageDialog('Invite ' .. a.name, 'Message (when / where)', 'interview', a.interview_msg)
            if msg and result(call('interview', m.name, a.id, msg)) then return back('interview') end
            reopen()
        end } end
        local training = a.status == 'training'
        options[#options + 1] = { title = training and 'Edit training note' or 'Needs training',
            description = training and short(a.training_msg, 50) or 'Passed the interview, train before hire', icon = 'fa-solid fa-graduation-cap', iconColor = UI.color.purple, onSelect = function()
            local msg = messageDialog('Training · ' .. a.name, 'What training they need (the applicant sees this)', 'training', a.training_msg)
            if msg and result(call('training', m.name, a.id, msg)) then return back('training') end
            reopen()
        end }
        options[#options + 1] = { title = promote and 'Accept & promote' or 'Accept & hire',
            description = promote and 'Pick their new rank, then confirm' or 'Pick a rank, then confirm', icon = promote and 'fa-solid fa-arrow-up' or 'fa-solid fa-user-check', iconColor = UI.color.green, onSelect = function()
            if promote and not a.memberGrade then
                notify(a.name .. ' doesn\'t work here any more.', 'error')
                return reopen()
            end
            local grade = pickRank(m, (promote and 'Promote ' or 'Hire ') .. a.name, promote and a.memberGrade or nil)
            local rankName
            for _, g in ipairs(m.grades or {}) do if g.level == grade then rankName = g.name end end
            if grade and UI.confirm(promote
                    and { header = 'Accept & promote', content = ('Accept %s\'s %s application and promote them to %s?'):format(a.name, a.typeLabel or 'application', rankName or grade), type = 'info', confirm = 'Promote' }
                    or { header = 'Accept & hire', content = ('Hire %s into %s?'):format(a.name, m.label), type = 'info', confirm = 'Hire' }) then
                if result(call('accept', m.name, a.id, grade)) then return back('accepted') end
            end
            reopen()
        end }
        options[#options + 1] = { title = 'Deny', description = 'The applicant sees your reason', icon = 'fa-solid fa-xmark', iconColor = UI.color.red, onSelect = function()
            local reason = messageDialog('Deny ' .. a.name, 'Reason (the applicant sees this)', 'deny')
            if reason and UI.confirm({ header = 'Deny application', content = ('Deny %s\'s application?'):format(a.name), type = 'error', confirm = 'Deny' }) then
                if result(call('deny', m.name, a.id, reason)) then return back('denied') end
            end
            reopen()
        end }
    end

    -- team vote: totals with a for / against bar; voting only while it's still open
    if a.votes then
        local mine, up, down = a.votes.mine, a.votes.up, a.votes.down
        local total = up + down
        options[#options + 1] = section('TEAM VOTE', ('%d vote%s'):format(total, total == 1 and '' or 's'))
        options[#options + 1] = { title = ('%d for · %d against'):format(up, down), icon = 'fa-solid fa-square-poll-vertical', readOnly = true,
            description = mine == 1 and 'You voted for' or (mine == -1 and 'You voted against' or 'You haven\'t voted'),
            progress = total > 0 and math.floor(up / total * 100) or 0, progressColor = UI.color.green, colorScheme = 'green',
            metadata = #a.votes.voters > 0 and a.votes.voters or nil }
        if not decided then
            options[#options + 1] = { title = mine == 1 and 'Remove your vote' or 'Vote for', icon = 'fa-solid fa-thumbs-up', iconColor = UI.color.green, onSelect = function()
                result(call('voteApplication', m.name, a.id, mine == 1 and 0 or 1)) reopen()
            end }
            options[#options + 1] = { title = mine == -1 and 'Remove your vote' or 'Vote against', icon = 'fa-solid fa-thumbs-down', iconColor = UI.color.red, onSelect = function()
                result(call('voteApplication', m.name, a.id, mine == -1 and 0 or -1)) reopen()
            end }
        end
    end

    -- answers: one popup with all of them, then each one short (hover for the full text)
    options[#options + 1] = section('ANSWERS', ('%d question%s'):format(#answers, #answers == 1 and '' or 's'))
    if #answers > 0 then
        options[#options + 1] = { title = 'Read full answers', description = 'Every answer in one window', icon = 'fa-solid fa-file-lines', arrow = true, onSelect = function()
            local parts = {}
            for _, ans in ipairs(answers) do
                parts[#parts + 1] = (UI.lation and '%s\n%s' or '**%s**  \n%s'):format(ans.label, answerText(ans))
            end
            UI.confirm({ header = 'Answers · ' .. a.name, content = table.concat(parts, '\n\n'), type = 'info', confirm = 'Done', cancel = 'Close' })
            reopen()
        end }
    end
    for _, ans in ipairs(answers) do
        local text = answerText(ans)
        options[#options + 1] = {
            title = ans.label, description = short(text, 60), icon = 'fa-regular fa-comment', readOnly = true,
            metadata = #text > 60 and { { label = 'Answer', value = text } } or nil,
        }
    end

    options[#options + 1] = section('NOTES', 'managers only')
    options[#options + 1] = { title = a.notes and a.notes ~= '' and 'Edit note' or 'Add note', icon = 'fa-solid fa-note-sticky',
        description = a.notes and a.notes ~= '' and short(a.notes, 50) or 'Only managers see notes', onSelect = function()
        local v = UI.input('Note · ' .. a.name, { { type = 'textarea', label = 'Note', default = a.notes, maxLength = 1000 } })
        if v then result(call('saveNote', m.name, a.id, v[1] or '')) end
        reopen()
    end }
    UI.registerMenu({ id = 'blaze_boss_app', title = ('%s · #%d'):format(a.name, a.id), menu = 'blaze_boss_apps', options = options,
        headerIcon = 'fa-solid fa-user', headerIconColor = f.color })
    UI.showMenu('blaze_boss_app')
end

--- Hiring settings (accepting on / off, edit form): moved out of the list so the applicants come first
local function openHiringSettings(m, filter)
    local types = m.appTypes or { { key = 'hiring', label = 'Hiring', open = m.appsOpen, review = true } }
    local many = #types > 1
    local options = {}
    -- one open / closed switch per application (Hiring, Command, ...)
    if many then options[#options + 1] = section('ACCEPTING APPLICATIONS') end
    for _, t in ipairs(types) do
        if t.review ~= false then
            options[#options + 1] = {
                title = (many and t.label or 'Accepting applications') .. ': ' .. (t.open and 'On' or 'Off'),
                icon = t.open and 'fa-solid fa-toggle-on' or 'fa-solid fa-toggle-off', iconColor = t.open and UI.color.green or UI.color.grey,
                description = (many and t.members and 'Members only · ' or '') .. 'Select to turn ' .. (t.open and 'off' or 'on'),
                onSelect = function()
                    local ok, msg, open = call('toggleApplications', m.name, t.key)
                    result(ok, msg)
                    if ok then
                        t.open = open
                        m.anyAppsOpen = false
                        for _, x in ipairs(types) do m.anyAppsOpen = m.anyAppsOpen or x.open end
                        if t.key == 'hiring' then m.appsOpen = open end
                    end
                    openApps(m, filter, true) -- the list behind it shows the new state too
                    openHiringSettings(m, filter)
                end,
            }
        end
    end
    if m.formEdit then
        if many then options[#options + 1] = section('APPLICATION FORMS') end
        for _, t in ipairs(types) do
            options[#options + 1] = { title = many and ('Edit form: ' .. t.label) or 'Edit application form',
                description = 'Name, age, phone and email are added automatically',
                icon = 'fa-solid fa-pen-to-square', arrow = true, onSelect = function() openFormEditor(m, t.key) end }
        end
    end
    if many and m.clearApps then options[#options + 1] = section('DATA') end
    if m.clearApps then
        options[#options + 1] = { title = 'Clear application data', description = 'Delete old or all applications (can\'t be undone)',
            icon = 'fa-solid fa-trash-can', iconColor = UI.color.red, onSelect = function()
            local v = UI.input('Clear application data · ' .. m.label, {
                { type = 'select', label = 'What to delete', required = true, default = 'closed', options = {
                    { value = 'closed', label = 'Closed only (accepted, denied, withdrawn)' },
                    { value = 'all', label = 'Everything (also ones still being reviewed)' },
                } },
            }, { submitText = 'Next' })
            local scope = v and v[1]
            if scope and UI.confirm({ header = 'Clear application data',
                    content = scope == 'all'
                        and ('Delete EVERY application for %s, including ones still being reviewed, with their votes and notes? Applicants lose their history and any re-apply wait. This can\'t be undone.'):format(m.label)
                        or ('Delete all accepted, denied and withdrawn applications for %s, with their votes and notes? Re-apply waits after a denial are cleared too. This can\'t be undone.'):format(m.label),
                    type = 'error', confirm = 'Delete' }) then
                result(call('clearApplications', m.name, scope))
                openApps(m, nil, true) -- the list behind it shows the new counts
            end
            openHiringSettings(m, filter)
        end }
    end
    UI.registerMenu({ id = 'blaze_boss_apps_settings', title = 'Hiring settings · ' .. m.label, menu = 'blaze_boss_apps', options = options,
        headerIcon = 'fa-solid fa-gear' })
    UI.showMenu('blaze_boss_apps_settings')
end

--- With no filter picked: open on what needs attention (To review, else the first status that has applications)
local function defaultFilter(counts)
    if (counts.new or 0) > 0 then return 'new' end
    for _, k in ipairs({ 'interview', 'training', 'accepted', 'denied', 'withdrawn' }) do
        if (counts[k] or 0) > 0 then return k, 'Nothing waiting for review' end
    end
    return 'new'
end

--- The Applications list. noShow = only rebuild it (so a submenu's back arrow shows fresh data).
openApps = function(m, filter, noShow)
    -- application types this manager can review (Hiring, Command, ...); m.typeFilter = only one of them
    local types = {}
    for _, t in ipairs(m.appTypes or {}) do if t.review ~= false then types[#types + 1] = t end end
    local many = #types > 1
    if not many then m.typeFilter = nil end
    local counts = call('getApplicationCounts', m.name, m.typeFilter) or {}
    local why
    if not filter then filter, why = defaultFilter(counts) end
    local list = call('getApplications', m.name, filter, m.typeFilter) or {}
    local showing = FILTER_BY[filter]
    local anyOpen = m.anyAppsOpen
    if anyOpen == nil then anyOpen = m.appsOpen end

    local options = {}
    -- which application (only when the job has more than one): All, Hiring, Command, ... with open counts
    if many then
        options[#options + 1] = section('APPLICATION')
        local allOpen = 0
        for _, t in ipairs(types) do allOpen = allOpen + ((counts.byType or {})[t.key] or 0) end
        options[#options + 1] = { title = ('All (%d open)'):format(allOpen), description = not m.typeFilter and 'Showing now' or 'Every application',
            icon = not m.typeFilter and 'fa-solid fa-circle-check' or 'fa-solid fa-layer-group', iconColor = UI.color.grey,
            onSelect = function() m.typeFilter = nil openApps(m, filter) end }
        for _, t in ipairs(types) do
            local active = m.typeFilter == t.key
            options[#options + 1] = { title = ('%s (%d open)'):format(t.label, (counts.byType or {})[t.key] or 0),
                description = active and 'Showing now' or ((t.members and 'Members only' or 'New hires') .. ' · ' .. (t.open and 'Open' or 'Closed')),
                icon = active and 'fa-solid fa-circle-check' or (t.members and 'fa-solid fa-user-tie' or 'fa-solid fa-file-signature'),
                iconColor = t.open and UI.color.blue or UI.color.grey,
                onSelect = function() m.typeFilter = t.key openApps(m, filter) end }
        end
    end

    -- filters first; Withdrawn only shows when it has applications (or you're on it)
    options[#options + 1] = section('FILTER')
    for _, f in ipairs(FILTERS) do
        local n, active = counts[f.key] or 0, f.key == filter
        if n > 0 or active or not f.hideEmpty then
            options[#options + 1] = {
                title = ('%s (%d)'):format(f.title, n),
                description = active and 'Showing now' or f.tip,
                icon = active and 'fa-solid fa-circle-check' or f.icon, iconColor = f.color,
                onSelect = function() openApps(m, f.key) end,
            }
        end
    end

    -- the applicants: short line (id · when · votes), hover for age, phone and the first answer
    options[#options + 1] = section(('SHOWING: %s · %d'):format((showing and showing.title or filter):upper(), #list), why)
    for _, a in ipairs(list) do
        local line = ('#%d · %s'):format(a.id, ago(a.mins))
        if many and not m.typeFilter and a.typeLabel then line = ('#%d · %s · %s'):format(a.id, a.typeLabel, ago(a.mins)) end
        if a.up then line = line .. (' · %d for · %d against'):format(a.up, a.down or 0) end
        if filter == 'all' then line = line .. ' · ' .. (STATUS_LABEL[a.status] or a.status) end
        options[#options + 1] = {
            title = a.name, description = line, arrow = true,
            icon = 'fa-solid fa-user', iconColor = (FILTER_BY[a.status] or {}).color,
            metadata = a.peek and #a.peek > 0 and a.peek or nil,
            onSelect = function() openApp(m, a.id, filter) end,
        }
    end
    if #list == 0 then options[#options + 1] = { title = 'No applications in this category', disabled = true } end

    options[#options + 1] = section('SETTINGS')
    local accepting
    if many then
        local on = {}
        for _, t in ipairs(types) do if t.open then on[#on + 1] = t.label end end
        accepting = #on > 0 and table.concat(on, ', ') or 'none'
    else
        accepting = m.appsOpen and 'On' or 'Off'
    end
    options[#options + 1] = { title = 'Hiring settings', icon = 'fa-solid fa-gear', arrow = true,
        description = ('Accepting: %s%s'):format(accepting, m.formEdit and (many and ' · Edit the forms' or ' · Edit the form') or ''),
        onSelect = function() openHiringSettings(m, filter) end }

    -- opened from a review point: no "back" to the boss menu (they may not be at a desk)
    local typeName = m.typeFilter and (function() for _, t in ipairs(types) do if t.key == m.typeFilter then return t.label end end end)()
    UI.registerMenu({ id = 'blaze_boss_apps', title = ('Applications · %s%s (%s)'):format(m.label, typeName and (' · ' .. typeName) or '', anyOpen and 'Open' or 'Closed'),
        menu = not m.fromReview and 'blaze_boss_main' or nil, options = options,
        headerIcon = 'fa-solid fa-file-signature', headerIconColor = anyOpen and UI.color.green or UI.color.grey })
    if not noShow then UI.showMenu('blaze_boss_apps') end
end

---------------------------------------------------------------------------
-- Funds
---------------------------------------------------------------------------
local openFunds

--- Blaze Banking: does this job's automatic paycheck go into the bank, or wait at a branch for staff to collect?
local function openPaychecks(m, pm)
    local function pick(mode)
        if mode == pm.mode then return openFunds(m) end
        local r = lib.callback.await('blaze_banking:server:societyAction', false, m.name, 'paycheckMode', { mode = mode })
        result(r and r.ok, r and r.msg)
        openFunds(m)
    end
    local w = pm.waiting or {}
    UI.registerMenu({ id = 'blaze_boss_paychecks', title = 'Paychecks · ' .. m.label, menu = 'blaze_boss_funds', options = {
        { title = 'Direct deposit' .. (pm.mode ~= 'collect' and ' (now)' or ''), description = 'Automatic paychecks go straight into staff bank accounts',
          icon = 'fa-solid fa-building-columns', iconColor = pm.mode ~= 'collect' and UI.color.green or nil, onSelect = function() pick('deposit') end },
        { title = 'Collect at the bank' .. (pm.mode == 'collect' and ' (now)' or ''), description = 'Paychecks wait at any bank branch until staff collect them, as cash or into checking',
          icon = 'fa-solid fa-money-check', iconColor = pm.mode == 'collect' and UI.color.green or nil, onSelect = function() pick('collect') end },
        { title = (w.total or 0) > 0 and ('%s waiting for %d %s'):format(money(w.total), w.people or 0, (w.people or 0) == 1 and 'person' or 'people') or 'Nothing waiting at the bank',
          description = 'Payroll runs and bonuses always go to the bank', icon = 'fa-solid fa-circle-info', readOnly = true },
    } })
    UI.showMenu('blaze_boss_paychecks')
end

local function moneyDialog(m, kind, confirmAbove)
    local deposit = kind == 'deposit'
    local v = UI.input(deposit and 'Deposit cash' or 'Withdraw cash', {
        { type = 'number', label = 'Amount', required = true, min = 1 },
        { type = 'input', label = 'Reason', required = true, minLength = 1, maxLength = 100 },
    })
    if not v or not v[1] then return end
    local amount = math.floor(v[1])
    if amount >= (confirmAbove or 5000) then
        if not UI.confirm({ header = deposit and 'Confirm deposit' or 'Confirm withdrawal',
                content = ('%s %s %s %s?'):format(deposit and 'Deposit' or 'Withdraw', money(amount), deposit and 'into' or 'from', m.label),
                type = deposit and 'info' or 'warning' }) then return end
    end
    result(call(kind, m.gtype, m.name, amount, v[2]))
end

openFunds = function(m)
    local d, err = call('getFunds', m.gtype, m.name)
    if not d then return notify(err or 'Funds are not available.', 'error') end
    local history = {}
    local KIND = { deposit = { '+', 'fa-solid fa-arrow-down', '#3DDC84' }, withdraw = { '-', 'fa-solid fa-arrow-up', '#F0A93B' }, bonus = { '-', 'fa-solid fa-gift', '#A78BFA' } }
    for _, h in ipairs(d.history or {}) do
        local k = KIND[h.type] or KIND.withdraw
        history[#history + 1] = {
            title = ('%s %s%s'):format(k[1], money(h.amount), h.type == 'bonus' and '  (bonus)' or ''),
            description = ('%s · %s · %s'):format(h.name or '?', short(h.reason or '', 40), h.at or ''),
            icon = k[2], iconColor = k[3], readOnly = true,
            metadata = #(h.reason or '') > 40 and { { label = 'Reason', value = h.reason } } or nil,
        }
    end
    if #history == 0 then history[1] = { title = 'No transactions yet', readOnly = true } end
    UI.registerMenu({ id = 'blaze_boss_funds_history', title = 'Recent history · ' .. m.label, menu = 'blaze_boss_funds', options = history })
    local options = {
        { title = 'Balance', description = money(d.balance), icon = 'fa-solid fa-building-columns', readOnly = true },
        { title = 'Deposit', description = 'Put your cash into the account', icon = 'fa-solid fa-money-bill-wave', onSelect = function() moneyDialog(m, 'deposit', d.confirmAbove) openFunds(m) end },
        { title = 'Withdraw', description = d.left and ('Your rank can take out %s more today'):format(money(math.max(0, d.left))) or 'Take cash out of the account',
          icon = 'fa-solid fa-hand-holding-dollar', onSelect = function() moneyDialog(m, 'withdraw', d.confirmAbove) openFunds(m) end },
    }
    if Config.funds.bonuses then
        options[#options + 1] = { title = 'Bonus everyone on duty', description = 'Each person on duty (except you) gets the amount in their bank',
            icon = 'fa-solid fa-gifts', iconColor = '#A78BFA', onSelect = function()
                local v = UI.input('Bonus everyone on duty', {
                    { type = 'number', label = ('Amount per person (max $%d)'):format(Config.funds.maxBonus or 5000), required = true, min = 1, max = Config.funds.maxBonus or 5000 },
                    { type = 'input', label = 'Reason', required = true, minLength = 1, maxLength = 100 },
                })
                if v and v[1] and UI.confirm({ header = 'Bonus everyone on duty', content = ('Pay %s to each person on duty? The total comes out of %s funds.'):format(money(v[1]), m.label), type = 'warning', confirm = 'Pay bonuses' }) then
                    result(call('bonus', m.gtype, m.name, 'onduty', nil, math.floor(v[1]), v[2]))
                end
                openFunds(m)
            end }
    end
    if m.gtype == 'job' and GetResourceState('blaze_banking') == 'started' then
        -- Blaze Banking: payroll with pay stubs, department cards, and who can touch the money
        local function bank(tab) return function() exports.blaze_banking:OpenSociety(m.name, tab) end end
        options[#options + 1] = { title = 'Payroll', description = 'Pay staff for their hours on duty, one person, or a bonus · everyone gets a pay stub',
            icon = 'fa-solid fa-money-check-dollar', iconColor = '#FF7A3D', onSelect = bank('payroll') }
        options[#options + 1] = { title = 'Department cards', description = 'Issue cards that charge this account, with weekly limits',
            icon = 'fa-solid fa-credit-card', iconColor = '#FF7A3D', onSelect = bank('cards') }
        options[#options + 1] = { title = 'Account access by rank', description = 'Who can view, deposit and withdraw, with daily limits',
            icon = 'fa-solid fa-user-shield', iconColor = '#FF7A3D', onSelect = bank('funds') }
        local pm = lib.callback.await('blaze_banking:server:paycheckMode', false, m.name)
        if pm and pm.on then
            local collect = pm.mode == 'collect'
            options[#options + 1] = { title = 'Paychecks: ' .. (collect and 'Collect at the bank' or 'Direct deposit'), arrow = true,
                description = (collect and 'Staff collect their paychecks at a bank branch' or 'Paychecks go straight into staff bank accounts')
                    .. (((pm.waiting or {}).total or 0) > 0 and (' · %s waiting'):format(money(pm.waiting.total)) or ''),
                icon = 'fa-solid fa-money-check', iconColor = '#FF7A3D', onSelect = function() openPaychecks(m, pm) end }
        end
    end
    options[#options + 1] = { title = 'Recent history', icon = 'fa-solid fa-clock-rotate-left', menu = 'blaze_boss_funds_history', arrow = true }
    UI.registerMenu({ id = 'blaze_boss_funds', title = 'Funds · ' .. money(d.balance), menu = 'blaze_boss_main', options = options })
    UI.showMenu('blaze_boss_funds')
end

---------------------------------------------------------------------------
-- Grade editor (Qbox, from qbx_management)
---------------------------------------------------------------------------
local function openGrades(m)
    local options = {}
    for _, g in ipairs(m.grades or {}) do
        options[#options + 1] = {
            title = g.name, icon = 'fa-solid fa-pen-to-square',
            description = ('Rank %d%s%s'):format(g.level, g.isboss and ' · Boss' or '', g.payment and (' · ' .. money(g.payment)) or ''),
            disabled = g.level > m.limit and g.level ~= m.ownGrade,
            onSelect = function()
                local fields = { { type = 'input', label = 'Rank name', default = g.name, required = true, minLength = 1, maxLength = 50 } }
                if m.gtype == 'job' then
                    fields[#fields + 1] = { type = 'number', label = 'Pay', default = g.payment or 0, min = 0, max = 1000000, required = true }
                end
                fields[#fields + 1] = { type = 'checkbox', label = 'Boss (can open this menu)', checked = g.isboss }
                if m.gtype == 'job' then fields[#fields + 1] = { type = 'checkbox', label = 'Bank access', checked = g.bankAuth } end
                local v = UI.input(('%s: %s'):format(m.label, g.name), fields)
                if v then
                    local data = { name = v[1] }
                    if m.gtype == 'job' then data.payment, data.isboss, data.bankAuth = v[2], v[3], v[4]
                    else data.isboss = v[2] end
                    result(call('modifyGrade', m.gtype, m.name, g.level, data))
                end
                openGroup(m.gtype, m.name, nil, m.asAdmin)
            end,
        }
    end
    UI.registerMenu({ id = 'blaze_boss_grades', title = 'Ranks · ' .. m.label, menu = 'blaze_boss_main', options = options })
    UI.showMenu('blaze_boss_grades')
end

---------------------------------------------------------------------------
-- Payroll, announcements, activity log
---------------------------------------------------------------------------
local function openPayroll(m)
    local d = call('getPayroll', m.gtype, m.name)
    if not d then return notify('Payroll isn\'t available.', 'error') end
    local options = {
        { title = 'One paycheck, everyone', description = money(d.perPaycheckAll), icon = 'fa-solid fa-users', readOnly = true },
        { title = 'One paycheck, on duty now', description = money(d.perPaycheckOnDuty), icon = 'fa-solid fa-user-check', iconColor = '#3DDC84', readOnly = true },
    }
    for i = #d.grades, 1, -1 do
        local g = d.grades[i]
        options[#options + 1] = { title = ('%s · %s'):format(g.name, money(g.pay)), icon = 'fa-solid fa-money-check-dollar', readOnly = true,
            description = ('%d member%s · %d on duty'):format(g.members, g.members == 1 and '' or 's', g.onduty) }
    end
    UI.registerMenu({ id = 'blaze_boss_payroll', title = 'Payroll · ' .. m.label, menu = 'blaze_boss_main', options = options })
    UI.showMenu('blaze_boss_payroll')
end

local function openAnnouncement(m)
    local a = call('getAnnouncement', m.gtype, m.name)
    local options = {}
    if a then
        options[#options + 1] = { title = 'Current announcement', description = short(a.message, 80), icon = 'fa-solid fa-bullhorn', iconColor = '#A78BFA', readOnly = true,
            metadata = { { label = 'From', value = a.by_name or '?' }, { label = 'Posted', value = a.at or '' }, { label = 'Message', value = a.message } } }
    else
        options[#options + 1] = { title = 'No announcement right now', icon = 'fa-solid fa-bullhorn', readOnly = true }
    end
    options[#options + 1] = { title = a and 'Post a new one' or 'Post announcement', icon = 'fa-solid fa-pen', description = 'On-duty staff see it now, others when they clock in',
        onSelect = function()
            local v = UI.input('Announcement · ' .. m.label, { { type = 'textarea', label = 'Message', required = true, minLength = 1, maxLength = 500 } })
            if v then result(call('postAnnouncement', m.gtype, m.name, v[1])) end
            openAnnouncement(m)
        end }
    options[#options + 1] = { title = 'Clear announcement', icon = 'fa-solid fa-eraser', disabled = not a, onSelect = function()
        if UI.confirm({ header = 'Clear announcement', content = 'Remove the current announcement?', type = 'warning', confirm = 'Clear' }) then
            result(call('postAnnouncement', m.gtype, m.name, ''))
        end
        openAnnouncement(m)
    end }
    UI.registerMenu({ id = 'blaze_boss_announce', title = 'Announcement · ' .. m.label, menu = 'blaze_boss_main', options = options })
    UI.showMenu('blaze_boss_announce')
end

local AUDIT_ICON = {
    hire = 'fa-solid fa-user-plus', accept = 'fa-solid fa-user-check', fire = 'fa-solid fa-user-slash', promote = 'fa-solid fa-arrow-up',
    demote = 'fa-solid fa-arrow-down', deposit = 'fa-solid fa-arrow-down', withdraw = 'fa-solid fa-arrow-up', bonus = 'fa-solid fa-gift',
    deny = 'fa-solid fa-xmark', interview = 'fa-solid fa-comments', record = 'fa-solid fa-folder-open', eotw = 'fa-solid fa-star',
    announce = 'fa-solid fa-bullhorn', callsign = 'fa-solid fa-hashtag', checkin = 'fa-solid fa-door-open',
}
local function openAudit(m)
    local rows = call('getAudit', m.gtype, m.name) or {}
    local options = {}
    for _, r in ipairs(rows) do
        options[#options + 1] = { title = short(r.message or r.event, 60), description = ('%s · %s'):format(r.actor or 'system', r.at or ''),
            icon = AUDIT_ICON[r.event] or 'fa-solid fa-circle-dot', readOnly = true,
            metadata = #(r.message or '') > 60 and { { label = 'Details', value = r.message } } or nil }
    end
    if #options == 0 then options[1] = { title = 'Nothing yet', readOnly = true } end
    UI.registerMenu({ id = 'blaze_boss_audit', title = 'Activity log · ' .. m.label, menu = 'blaze_boss_main', options = options })
    UI.showMenu('blaze_boss_audit')
end

---------------------------------------------------------------------------
-- Main menu
---------------------------------------------------------------------------
local function openPicker(list)
    local options = {}
    for _, g in ipairs(list) do
        options[#options + 1] = { title = g.label, description = g.gtype == 'gang' and 'Gang' or 'Job', icon = g.gtype == 'gang' and 'fa-solid fa-users-rectangle' or 'fa-solid fa-briefcase',
            arrow = true, onSelect = function() openGroup(g.gtype, g.name, true) end }
    end
    UI.registerMenu({ id = 'blaze_boss_pick', title = 'Pick a job', options = options })
    UI.showMenu('blaze_boss_pick')
end

--- asAdmin = opened from the admin menu (/bossmenuadmin > Boss menus): full access, checked on the server
openGroup = function(gtype, name, fromPicker, asAdmin)
    local m = call('getMenu', gtype, name, asAdmin == true)
    if not m then return notify('You are not a manager here.', 'error') end
    m.asAdmin = asAdmin == true and m.asAdmin
    local options = {
        { title = gtype == 'gang' and 'Members' or 'Staff', description = 'Promote, demote, ' .. (m.callsigns and 'callsigns, ' or '') .. (gtype == 'gang' and 'kick' or 'fire'),
          icon = 'fa-solid fa-users', arrow = true, onSelect = function() openStaff(m) end },
        { title = 'Hire', description = 'Hire someone nearby or by server ID', icon = 'fa-solid fa-user-plus', arrow = true, onSelect = function() openHire(m) end },
    }
    if m.apps then
        local new = m.newApps or 0
        options[#options + 1] = { title = 'Applications', icon = 'fa-solid fa-file-signature', arrow = true,
            description = ('%d new%s%s · %s'):format(new, (m.interviews or 0) > 0 and (' · %d interview%s'):format(m.interviews, m.interviews == 1 and '' or 's') or '',
                (m.training or 0) > 0 and (' · %d in training'):format(m.training) or '', (m.anyAppsOpen or m.appsOpen) and 'Open' or 'Closed'),
            onSelect = function() openApps(m) end,
            keybind = new > 0 and (new .. ' new') or ((m.anyAppsOpen or m.appsOpen) and 'Open' or 'Closed'), iconAnimation = new > 0 and 'beat' or nil }
    end
    if m.funds then
        options[#options + 1] = { title = 'Funds', description = 'Balance: ' .. money(m.balance), icon = 'fa-solid fa-building-columns', arrow = true, onSelect = function() openFunds(m) end,
            keybind = money(m.balance) }
    end
    if m.gradeEdit then
        options[#options + 1] = { title = 'Manage ranks', description = 'Rank names, pay and boss access', icon = 'fa-solid fa-clipboard-list', arrow = true, onSelect = function() openGrades(m) end }
    end
    local FT = Config.features or {}
    if gtype == 'job' and Config.funds.payroll then
        options[#options + 1] = { title = 'Payroll', description = 'Pay per rank and what a paycheck costs', icon = 'fa-solid fa-file-invoice-dollar', arrow = true, onSelect = function() openPayroll(m) end }
    end
    if FT.announcements then
        options[#options + 1] = { title = 'Announcement', description = 'Post a message to your department', icon = 'fa-solid fa-bullhorn', arrow = true, onSelect = function() openAnnouncement(m) end }
    end
    if (Config.outfits or {}).enabled and BMC then
        options[#options + 1] = { title = 'Outfits', description = 'Save uniforms for your ranks', icon = 'fa-solid fa-shirt', arrow = true,
            onSelect = function() BMC.openOutfitManager(m) end }
    end
    if ((Config.managerPlacement or {}).enabled or m.isAdmin) and BMC and BMC.openLocations then
        options[#options + 1] = { title = 'Locations', description = 'Boss desk, duty, wardrobe and application points', icon = 'fa-solid fa-location-dot', arrow = true,
            onSelect = function() BMC.openLocations(m) end }
    end
    local CT = Config.contract or {}
    if CT.enabled and BMC and (CT.editor == 'management' or (CT.editor == 'admin' and m.isAdmin)) then
        options[#options + 1] = { title = 'Employment contract', description = 'Edit the contract new hires sign', icon = 'fa-solid fa-file-contract', arrow = true,
            onSelect = function() BMC.openContractEditor(m) end }
    end
    if FT.auditLog then
        options[#options + 1] = { title = 'Activity log', description = 'Recent hires, promotions, money moves…', icon = 'fa-solid fa-list-check', arrow = true, onSelect = function() openAudit(m) end }
    end
    for _, item in pairs(dynamicItems) do
        if item.args and type(item.args.type) == 'string' and item.args.type:lower() == gtype then options[#options + 1] = item end
    end
    -- Lation UI: coloured icons per section, a header icon and a subtitle (ox_lib ignores these)
    local C = UI.color
    local ICON_COLOR = {
        ['fa-solid fa-users'] = C.blue, ['fa-solid fa-user-plus'] = C.green, ['fa-solid fa-file-signature'] = C.purple,
        ['fa-solid fa-building-columns'] = C.gold, ['fa-solid fa-clipboard-list'] = C.teal, ['fa-solid fa-file-invoice-dollar'] = C.gold,
        ['fa-solid fa-bullhorn'] = C.amber, ['fa-solid fa-shirt'] = C.pink, ['fa-solid fa-location-dot'] = C.red,
        ['fa-solid fa-file-contract'] = C.teal, ['fa-solid fa-list-check'] = C.grey,
    }
    for _, o in ipairs(options) do o.iconColor = o.iconColor or ICON_COLOR[o.icon] end
    UI.registerMenu({ id = 'blaze_boss_main', title = m.label .. (m.asAdmin and ' · Admin' or ' · Management'),
        subtitle = m.asAdmin and 'Admin access · every action is logged' or (gtype == 'gang' and 'Gang management' or 'Department management'),
        headerIcon = gtype == 'gang' and 'fa-solid fa-users-rectangle' or 'fa-solid fa-briefcase',
        headerIconColor = m.asAdmin and C.red or C.blue,
        menu = m.asAdmin and 'blaze_boss_admin_groups' or (fromPicker and 'blaze_boss_pick' or nil), options = options })
    UI.showMenu('blaze_boss_main')
end

--- Open the boss menu. job = a job name (or nil to pick). gtype defaults to 'job'.
local function openBossMenu(job, gtype)
    refreshManaged()
    if job then
        gtype = gtype or 'job'
        if not managed[gtype .. ':' .. job] then return notify('You are not a manager here.', 'error') end
        return openGroup(gtype, job)
    end
    local list = {}
    for _, g in ipairs(myGroups) do if not gtype or g.gtype == gtype then list[#list + 1] = g end end
    if #list == 0 then return notify('You are not a manager of any ' .. (gtype or 'job') .. '.', 'error') end
    if #list == 1 then return openGroup(list[1].gtype, list[1].name) end
    openPicker(list)
end
exports('openBossMenu', function(job) openBossMenu(job, 'job') end)

---------------------------------------------------------------------------
-- Applicants
---------------------------------------------------------------------------
local function applyFor(job, key)
    local form = call('getForm', job, key)
    if not form then return notify('This job doesn\'t take applications.', 'error', 'Application') end
    local what = form.label .. (form.typeLabel and form.type ~= 'hiring' and (' ' .. form.typeLabel) or '')
    if not form.open then return notify(('%s is not accepting applications right now.'):format(what), 'error', 'Application') end
    -- phone number and email come from their phone; when one is required but not set up, say so before the form
    if form.contactMissing then return notify(form.contactMissing, 'error', 'Application') end
    local contact = form.contact or {}
    local reach = {}
    if contact.phone then reach[#reach + 1] = 'number' end
    if contact.email then reach[#reach + 1] = 'email' end
    local note = #reach > 0
        and ('The hiring team will reach you at the %s on your application, so make sure they\'re yours and up to date.'):format(table.concat(reach, ' and '))
        or 'Answer honestly. The hiring team reads every application.'
    if not UI.confirm({ header = 'Apply for ' .. what, content = (form.intro ~= '' and form.intro or 'Thanks for your interest in joining us. Fill in the form below to apply.') .. '\n\n' .. note,
            type = 'info', confirm = 'Start' }) then return end
    -- shown at the top of the form, filled in and locked (the server reads them from the phone again on send)
    local fixed = {}
    if form.applicant then fixed[#fixed + 1] = { type = 'input', label = 'Full name', default = form.applicant, disabled = true, icon = 'user' } end
    if form.age then fixed[#fixed + 1] = { type = 'input', label = 'Age', default = tostring(form.age), disabled = true, icon = 'cake-candles' } end
    if contact.phone then fixed[#fixed + 1] = { type = 'input', label = 'Contact number', default = contact.phone, disabled = true, icon = 'phone' } end
    if contact.email then fixed[#fixed + 1] = { type = 'input', label = 'Email address', default = contact.email, disabled = true, icon = 'envelope' } end
    local fields, answers = nil, nil
    while true do
        fields = buildFields(form.applyQuestions or form.questions, answers)
        for i = #fixed, 1, -1 do table.insert(fields, 1, fixed[i]) end
        local v = UI.input('Apply · ' .. what, fields, { submitText = 'Send application' })
        if not v then return end
        local own = {}
        for i = #fixed + 1, #fields do own[i - #fixed] = v[i] end -- the form's own answers, without the phone / email lines
        v = own
        local ok, msg = call('submitApplication', job, v, form.type)
        if ok then return notify(msg, 'success', 'Application') end
        notify(msg or 'Your application could not be sent.', 'error', 'Application')
        if msg and (msg:find('already') or msg:find('not accepting') or msg:find('denied') or msg:find('turned off') or msg:find('doesn\'t take')
            or msg:find('before you apply') or msg:find('at least %d+ to work here') or msg:find('can apply') or msg:find('or higher') or msg:find('doesn\'t exist')) then return end
        answers = v
    end
end

--- Apply at a job. With more than one application (Hiring, Command, ...) the player picks one first;
--- when only one is open to them, it goes straight to that form.
local function openApplication(job)
    if not Config.jobs[job] then return end
    local d = call('getApplyTypes', job)
    if not d or not d.types or #d.types == 0 then return notify('This job doesn\'t take applications.', 'error', 'Application') end
    if #d.types == 1 then
        local t = d.types[1]
        if not t.ok then return notify(t.why == 'Not accepting applications right now' and ('%s is not accepting applications right now.'):format(d.label) or (t.why .. '.'), 'error', 'Application') end
        return applyFor(job, t.key)
    end
    local usable = {}
    for _, t in ipairs(d.types) do if t.ok then usable[#usable + 1] = t end end
    -- only one they can use (for example outsiders: just Hiring): skip the picker
    if #usable == 1 and not usable[1].members then return applyFor(job, usable[1].key) end
    local options = {}
    for _, t in ipairs(d.types) do
        options[#options + 1] = {
            title = t.label, description = t.ok and (t.description or 'Apply') or t.why, disabled = not t.ok, arrow = t.ok,
            icon = t.members and 'fa-solid fa-user-tie' or 'fa-solid fa-file-signature', iconColor = t.ok and UI.color.blue or UI.color.grey,
            onSelect = function() applyFor(job, t.key) end,
        }
    end
    UI.registerMenu({ id = 'blaze_boss_apply_pick', title = 'Apply · ' .. d.label, options = options, headerIcon = 'fa-solid fa-file-signature',
        subtitle = 'Pick an application' })
    UI.showMenu('blaze_boss_apply_pick')
end
exports('openApplication', openApplication)

---------------------------------------------------------------------------
-- My applications (status menu: /applicationstatus, the application point, or the export)
---------------------------------------------------------------------------
local STATUS_COLOR = { new = '#5AA9FF', interview = '#F0A93B', training = '#A78BFA', accepted = '#3DDC84', denied = '#E5484D', withdrawn = '#8F99A5' }
local openMyApplications

local function openMyApplication(a, job)
    local options = {
        { title = a.statusLabel or a.status, description = a.message, icon = STATUS_ICON[a.status] or 'fa-solid fa-file',
          iconColor = STATUS_COLOR[a.status], readOnly = true },
    }
    if a.status == 'interview' and a.interviewMsg then
        options[#options + 1] = { title = 'Interview details', description = short(a.interviewMsg, 80), icon = 'fa-solid fa-comments', readOnly = true,
            metadata = #a.interviewMsg > 80 and { { label = 'Message', value = a.interviewMsg } } or nil }
    end
    if a.status == 'training' and a.trainingMsg then
        options[#options + 1] = { title = 'Training needed', description = short(a.trainingMsg, 80), icon = 'fa-solid fa-graduation-cap', readOnly = true,
            metadata = #a.trainingMsg > 80 and { { label = 'Message', value = a.trainingMsg } } or nil }
    end
    if a.status == 'denied' then
        if a.denyReason then
            options[#options + 1] = { title = 'Reason', description = short(a.denyReason, 80), icon = 'fa-solid fa-circle-info', readOnly = true,
                metadata = #a.denyReason > 80 and { { label = 'Reason', value = a.denyReason } } or nil }
        end
        options[#options + 1] = { title = a.reapplyAt and ('You can apply again after ' .. a.reapplyAt) or 'You can apply again',
            icon = 'fa-solid fa-hourglass-half', readOnly = true }
    end
    options[#options + 1] = { title = 'Sent', description = a.created or '', icon = 'fa-regular fa-calendar', readOnly = true }
    if a.reviewedBy then
        options[#options + 1] = { title = 'Reviewed by', description = ('%s · %s'):format(a.reviewedBy, a.updated or ''), icon = 'fa-solid fa-user-tie', readOnly = true }
    end
    for _, ans in ipairs(a.answers or {}) do
        local text = answerText(ans)
        options[#options + 1] = { title = ans.label, description = short(text, 80), icon = 'fa-regular fa-comment', readOnly = true,
            metadata = #text > 80 and { { label = 'Your answer', value = text } } or nil }
    end
    if Config.applications.allowWithdraw and (a.status == 'new' or a.status == 'interview' or a.status == 'training') then
        options[#options + 1] = { title = 'Withdraw application', icon = 'fa-solid fa-rotate-left', iconColor = '#E5484D', onSelect = function()
            if UI.confirm({ header = 'Withdraw application', content = ('Withdraw your %s application? You can apply again later.'):format(a.jobLabel), type = 'warning', confirm = 'Withdraw' }) then
                result(call('withdrawApplication', a.id))
            end
            openMyApplications(job)
        end }
    end
    UI.registerMenu({ id = 'blaze_boss_myapp', title = ('%s%s · Application #%d'):format(a.jobLabel, a.typeLabel and (' ' .. a.typeLabel) or '', a.id), menu = 'blaze_boss_myapps', options = options })
    UI.showMenu('blaze_boss_myapp')
end

--- job = nil lists every job they applied to; a job name shows only that job
openMyApplications = function(job)
    if not Config.applications.enabled then return notify('Applications are turned off on this server.', 'error', 'Application') end
    local list = call('getMyApplications', job) or {}
    local options = {}
    for _, a in ipairs(list) do
        options[#options + 1] = {
            title = a.jobLabel .. (a.typeLabel and (' · ' .. a.typeLabel) or ''), description = ('%s · %s'):format(a.statusLabel or a.status, a.created or ''),
            icon = STATUS_ICON[a.status] or 'fa-solid fa-file', iconColor = STATUS_COLOR[a.status], arrow = true,
            onSelect = function() openMyApplication(a, job) end,
        }
    end
    if #options == 0 then
        options[1] = { title = job and 'You haven\'t applied here yet' or 'You haven\'t applied anywhere yet',
            description = 'Find an application point to apply', icon = 'fa-solid fa-circle-info', readOnly = true }
    end
    local title = job and ((Config.jobs[job] or {}).label or job) .. ' · My applications' or 'My applications'
    UI.registerMenu({ id = 'blaze_boss_myapps', title = title, options = options })
    UI.showMenu('blaze_boss_myapps')
end

local function openApplicationStatus(job)
    if job and not Config.jobs[job] then return end
    openMyApplications(job)
end
exports('openApplicationStatus', openApplicationStatus)

if Config.applications.enabled and Config.applications.statusCommand then
    RegisterCommand(Config.applications.statusCommand, function() openMyApplications(nil) end, false)
    TriggerEvent('chat:addSuggestion', '/' .. Config.applications.statusCommand, 'See the status of your job applications')
end

---------------------------------------------------------------------------
-- Review point: straight to that job's applications (managers only; the server checks)
---------------------------------------------------------------------------
local function openReview(job)
    local m = call('getMenu', 'job', job)
    if not m or not m.apps then return notify('You can\'t review applications here.', 'error') end
    m.fromReview = true
    openApps(m)
end

---------------------------------------------------------------------------
-- Hire consent (from qbx_management)
---------------------------------------------------------------------------
--- offer = { template, values = { job, rank, pay, probation, employee, manager, manager_rank, date, number }, contract, style, expectedName }
lib.callback.register(RES .. ':client:confirmHire', function(offer, seconds)
    if offer.contract then return BMC.signContract(offer, seconds) end -- client/features.lua
    local v = offer.values or {}
    local open = true
    SetTimeout((seconds or 30) * 1000, function() if open then UI.closeConfirm() end end)
    local ok = UI.confirm({ header = 'Job offer', content = ('%s (%s) wants to hire you into %s as %s. Do you accept?'):format(v.manager or '?', v.manager_rank or '', v.job or '?', v.rank or '?'),
        type = 'info', confirm = 'Accept', cancel = 'Decline' })
    open = false
    return { accepted = ok }
end)

---------------------------------------------------------------------------
-- Points -> targets
---------------------------------------------------------------------------
local handles = {}

local function buildTargets(points)
    for _, h in ipairs(handles) do Target.remove(h) end
    handles = {}
    local seen = {} -- the same kind of point for the same group twice on one spot would show its options twice
    for _, p in ipairs(points or {}) do
        local coords = vec3(p.coords.x, p.coords.y, p.coords.z)
        local key = p.type .. ':' .. p.gtype .. ':' .. p.group
        local dup = false
        for _, c in ipairs(seen[key] or {}) do if #(c - coords) < 1.5 then dup = true break end end
        seen[key] = seen[key] or {}
        table.insert(seen[key], coords)
        if dup then p.dup = true goto continue end
        local cfg = (p.gtype == 'gang' and (Config.gangs or {}) or Config.jobs)[p.group] or {}
        local label = cfg.label or p.group
        local options
        if p.type == 'boss' then
            options = { {
                name = 'blaze_boss_desk', label = label .. ' management', icon = 'fa-solid fa-briefcase',
                canInteract = function() return managed[p.gtype .. ':' .. p.group] == true end,
                onSelect = function() openGroup(p.gtype, p.group) end,
            } }
        elseif p.type == 'duty' then
            options = { {
                name = 'blaze_boss_duty', label = 'Time clock · ' .. label, icon = 'fa-solid fa-clock',
                canInteract = function() return member[p.gtype .. ':' .. p.group] == true end,
                onSelect = function()
                    -- 'clock' = the time clock screen, 'instant' = just toggle duty
                    if (Config.duty or {}).style ~= 'instant' and BMC and BMC.openClock then return BMC.openClock(p.group) end
                    local ok, msg, onDuty = call('toggleDuty', p.group)
                    lib.notify({ title = label, description = msg or (ok and 'Done.' or 'That didn\'t work.'), type = ok and (onDuty and 'success' or 'inform') or 'error' })
                end,
            } }
        elseif p.type == 'outfits' then
            options = {
                { name = 'blaze_boss_wardrobe', label = label .. ' wardrobe', icon = 'fa-solid fa-shirt',
                  canInteract = function() return member[p.gtype .. ':' .. p.group] == true or managed[p.gtype .. ':' .. p.group] == true end,
                  onSelect = function() BMC.openWardrobe(p.gtype, p.group, label) end },
                { name = 'blaze_boss_ownclothes', label = 'Back to my own clothes', icon = 'fa-solid fa-person',
                  canInteract = function() return member[p.gtype .. ':' .. p.group] == true or managed[p.gtype .. ':' .. p.group] == true end,
                  onSelect = function() BMC.ownClothes() end },
            }
        elseif p.type == 'review' then
            options = { {
                name = 'blaze_boss_review', label = 'Review ' .. label .. ' applications', icon = 'fa-solid fa-clipboard-check',
                canInteract = function() return managed[p.gtype .. ':' .. p.group] == true end,
                onSelect = function() openReview(p.group) end,
            } }
            if Config.applications.interviewCheckIn then
                -- applicants invited to an interview check in here (the server checks they have one)
                options[#options + 1] = {
                    name = 'blaze_boss_checkin', label = 'Check in for interview', icon = 'fa-solid fa-door-open',
                    canInteract = function() return managed[p.gtype .. ':' .. p.group] ~= true end,
                    onSelect = function() result(call('interviewCheckIn', p.group)) end,
                }
            end
        else
            options = {
                { name = 'blaze_boss_apply', label = 'Apply for ' .. label, icon = 'fa-solid fa-file-signature', onSelect = function() openApplication(p.group) end },
                { name = 'blaze_boss_status', label = 'My application status', icon = 'fa-solid fa-circle-info', onSelect = function() openApplicationStatus(p.group) end },
            }
        end
        p.targetOptions = options -- a PED / prop at the point gets the same options (client/features.lua)
        -- With a target script, a point with a PED or prop is targeted on that entity only (not the floor under it)
        if not (Bridge.target ~= 'none' and BMC and BMC.pointLook and BMC.pointLook(p)) then
            handles[#handles + 1] = Target.addPoint({ coords = coords, radius = p.radius or 1.0, options = options })
        end
        ::continue::
    end
    if BMC then BMC.onPoints(points) end -- PEDs / props at points (client/features.lua)
end

RegisterNetEvent(RES .. ':client:points', function(points) buildTargets(points) end)
-- "View as" preview started/stopped (/bossmenutest): refresh which desks and menus this player gets
RegisterNetEvent(RES .. ':client:viewAs', function() refreshManaged() end)
-- From the radial menu (client/features.lua). Local events only; the server re-checks everything.
AddEventHandler(RES .. ':client:openGroup', function(gtype, name) openGroup(gtype, name) end)
-- admin menu (client/admin.lua): open a group's boss menu with admin access
if BMC then BMC.openGroupAsAdmin = function(gtype, name) openGroup(gtype, name, nil, true) end end
AddEventHandler(RES .. ':client:openReview', function(job) openReview(job) end)

CreateThread(function()
    Wait(1000)
    refreshManaged()
    buildTargets(call('getPoints'))
end)

AddEventHandler('onResourceStop', function(res)
    if res ~= RES then return end
    for _, h in ipairs(handles) do pcall(Target.remove, h) end
end)

---------------------------------------------------------------------------
-- qbx_management / qb-bossmenu compatibility
---------------------------------------------------------------------------
--- menuItem = ox-style menu option with args.type = 'job'|'gang' (any case). Returns an id.
local function addMenuItem(menuItem)
    if type(menuItem) ~= 'table' or type(menuItem.args) ~= 'table' or not menuItem.args.type then return end
    local id = #dynamicItems + 1
    dynamicItems[id] = lib.table.deepclone(menuItem)
    return id
end
local function removeMenuItem(id) dynamicItems[id] = nil end
local function compatOpen(gtype) openBossMenu(nil, gtype == 'gang' and 'gang' or 'job') end

exports('OpenBossMenu', compatOpen)
exports('AddBossMenuItem', addMenuItem)
exports('AddGangMenuItem', addMenuItem)
exports('RemoveBossMenuItem', removeMenuItem)
exports('RemoveGangMenuItem', removeMenuItem)

if Config.qbxManagementCompat and GetResourceState('qbx_management') ~= 'started' then
    -- exports.qbx_management:X() calls from other scripts land here while qbx_management is stopped
    local map = { OpenBossMenu = compatOpen, AddBossMenuItem = addMenuItem, AddGangMenuItem = addMenuItem,
        RemoveBossMenuItem = removeMenuItem, RemoveGangMenuItem = removeMenuItem }
    for name, fn in pairs(map) do
        AddEventHandler(('__cfx_export_qbx_management_%s'):format(name), function(setCB) setCB(fn) end)
    end
    RegisterNetEvent('qb-bossmenu:client:OpenMenu', function() compatOpen('job') end)
    RegisterNetEvent('qb-gangmenu:client:OpenMenu', function() compatOpen('gang') end)
end
