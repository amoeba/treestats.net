class AllegianceChain
  MAX_PATRONS = 200
  MAX_NODES = 10_000

  def initialize(server, name)
    @server = server
    @name = name
  end

  def get_chain(highest_patron = find_highest_patron)
    return "{}" if highest_patron.nil?

    walk_chain_it(highest_patron)
  end

  # The route checks Redis between the upward and downward traversals.
  def find_highest_patron
    patrons = links_for(@name, 'p.name', MAX_PATRONS)
    return nil unless patrons.key?(@name)

    current = @name
    MAX_PATRONS.times do
      patron = patrons[current]
      break unless patron

      current = patron
    end
    current
  end

  def walk_chain_it(start)
    vassals = links_for(start, 'v.name', MAX_NODES - 1)
    tree = { 'name' => start, 'children' => nil }
    pending = [tree]
    seen = { start => true }

    MAX_NODES.times do
      node = pending.pop
      break unless node

      name = node['name']
      next unless vassals.key?(name)

      children = vassals[name]
      if children.nil? || children.empty?
        node.delete('children')
        next
      end

      node['children'] = children.sort.filter_map do |child|
        next if seen[child]

        seen[child] = true
        { 'name' => child, 'children' => nil }
      end
      node['children'].reverse_each { |child| pending << child }
    end

    tree
  end

  private

  def links_for(start, field, max_depth)
    graph_links(start, field, max_depth)
  rescue Mongo::Error::OperationFailure => error
    # MongoDB 7 limits $graphLookup to 100 MB, including full character records.
    raise unless error.code == 40099

    links_by_level(start, field, max_depth)
  end

  def graph_links(start, field, max_depth)
    # Use the stored Mongoid names. Both the starting character and every
    # recursive match must belong to this server.
    collection = Character.collection
    collection.aggregate([
      { '$match' => { 's' => @server, 'n' => start } },
      { '$limit' => 1 },
      { '$project' => { '_id' => 0, 'n' => 1 } },
      { '$graphLookup' => {
        'from' => collection.name,
        'startWith' => '$n',
        'connectFromField' => field,
        'connectToField' => 'n',
        'restrictSearchWithMatch' => { 's' => @server },
        'maxDepth' => max_depth,
        'as' => 'member'
      } },
      # Unwind immediately so a large tree need not fit in one BSON result.
      { '$unwind' => '$member' },
      { '$project' => { '_id' => 0, 'name' => '$member.n', 'links' => "$member.#{field}" } }
    ]).to_h { |row| [row['name'], row['links']] }
  end

  def links_by_level(start, field, max_depth)
    links = {}
    pending = [start]
    (max_depth + 1).times do
      break if pending.empty?

      following = []
      pending.each_slice(500) do |names|
        Character.collection.aggregate([
          { '$match' => { 's' => @server, 'n' => { '$in' => names } } },
          { '$project' => { '_id' => 0, 'name' => '$n', 'links' => "$#{field}" } }
        ]).each do |row|
          links[row['name']] = row['links']
          following.concat(Array(row['links']))
        end
      end
      pending = following.uniq.reject { |name| links.key?(name) }
    end
    links
  end
end
