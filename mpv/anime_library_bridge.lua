-- Portable progress recorder, loaded only for videos launched by this library.
local mp = require('mp')
local utils = require('mp.utils')
local options = require('mp.options')
local opts = {data_dir = ''}
options.read_options(opts, 'anime_library_bridge')
if opts.data_dir == '' then return end
local output = utils.join_path(opts.data_dir, 'progress.json')
local started = false
local function read()
    local f = io.open(output, 'rb')
    if not f then return {} end
    local text = f:read('*a'); f:close()
    return utils.parse_json(text) or {}
end
local function record(final)
    local file = mp.get_property('path')
    local duration = mp.get_property_number('duration', 0)
    local position = mp.get_property_number('time-pos', 0)
    if not file or duration <= 0 or file:match('^%a+://') then return end
    -- Merge the latest disk content so other library-started players do not lose progress.
    local data = read()
    local item = data[file] or {}
    item.d, item.p, item.t = duration, position, os.time()
    item.done = item.done or position / duration >= 0.9
    if final and started then item.plays = (item.plays or 0) + 1; started = false end
    data[file] = item
    local f = io.open(output, 'wb')
    if f then f:write(utils.format_json(data)); f:close() end
end
mp.register_event('file-loaded', function()
    started = true
    local data, file = read(), mp.get_property('path')
    local item = data[file]
    if item and not item.done and (item.p or 0) > 3 and mp.get_property_number('time-pos', 0) < 1 then
        mp.commandv('seek', tostring(item.p), 'absolute', 'exact')
    end
end)
mp.add_periodic_timer(5, function() record(false) end)
mp.add_hook('on_unload', 50, function() record(true) end)
mp.register_event('shutdown', function() record(true) end)
