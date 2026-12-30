local args = rex.args
for _, block in ipairs(rex.session.list_blocks({}).blocks) do
    if block.block_id == args.id then
        if args.previous and block.label ~= args.title then return end
        local label = args.previous and args.previous:sub(2) or args.title
        rex.session.set_block_label({block_id = block.block_id, label = label})
        if not args.previous then print(block.label or "") end
        return
    end
end
error("No matching Rex block")
