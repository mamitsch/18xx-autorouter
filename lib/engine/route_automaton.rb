# frozen_string_literal: true

module Engine
  # All routes of the map's track network, kept up to date as tiles change.
  #
  # Every stop holds the partial routes that end at it. When the map changes, new
  # partial routes offer themselves to the neighbouring stops in rounds, until no stop
  # takes a new one. A stop takes a route if neither the stop nor any piece of track
  # is used twice and some train is long enough. Routes over removed track go with it.
  # Tokens are not part of the network: they only decide which finished routes a
  # corporation may run, so the network serves every corporation.
  #
  # Partial routes form trees and live in flat integer arrays, so the browser keeps
  # them as packed small integers. The auto-router turns the routes into Engine::Route
  # objects and lets the game check them, so the game's own rules stay the only rules.
  class RouteAutomaton
    class Unsupported < StandardError; end
    class TooManyRoutes < StandardError; end

    SIDES = 6
    PIECES_PER_HEX = 8
    BYTES_PER_PARTIAL_ROUTE = 100
    DEFAULT_MEMORY_MB = 100
    NONE = -1

    attr_reader :partial_routes
    attr_accessor :max_partial_routes

    def self.max_partial_routes(memory_mb)
      (memory_mb * 1_000_000 / BYTES_PER_PARTIAL_ROUTE).floor
    end

    def initialize(game, max_partial_routes: self.class.max_partial_routes(DEFAULT_MEMORY_MB))
      @game = game
      @max_partial_routes = max_partial_routes
      @hexes = game.hexes
      @hex_index = {}
      @hexes.each_with_index { |hex, index| @hex_index[hex.id] = index }
      @seen_tile = Array.new(@hexes.size)
      @seen_rotation = Array.new(@hexes.size)
      @failed = nil

      @stop_place = []
      @stop_node = []
      @stop_size = []
      @stop_cities = []
      @stop_links = []
      @stop_head = []
      @stop_by_place = {}
      @free_stops = []

      @link_key = []
      @link_a = []
      @link_b = []
      @link_pieces = []
      @link_paths = []
      @link_hexes = []
      @link_a_terminal = []
      @link_b_terminal = []
      @link_head = []
      @link_by_key = {}
      @hex_links = {}
      @free_links = []

      @parent = []
      @stop = []
      @start = []
      @link = []
      @size = []
      @cities = []
      @first_child = []
      @next_sibling = []
      @prev_sibling = []
      @next_end = []
      @prev_end = []
      @next_link = []
      @prev_link = []
      @free = []
      @partial_routes = 0

      @limit_size = []
      @limit_cities = []
    end

    # limits: [size, cities] pairs. A size counts each stop by its visit cost, cities
    # count every stop but towns. Raises Unsupported or TooManyRoutes; the network is
    # then unusable and every later call raises again.
    def update(limits)
      raise @failed if @failed

      update_tiles
      allow(limits)
    rescue Unsupported, TooManyRoutes => e
      @failed = e
      raise
    end

    # Yields each route a corporation may run once: the nodes in travel order, for
    # each step the paths between two nodes, and the route's size and cities. A route must touch a stop tokened
    # by the corporation and must not run through a stop that blocks it.
    def each_route(corporation, limits)
      own = {}
      blocked = {}
      s = 0
      while s < @stop_node.size
        node = @stop_node[s]
        if node
          own[s] = true if node.tokened_by?(corporation)
          blocked[s] = true if node.blocks?(corporation)
        end
        s += 1
      end

      todo = []
      own.each_key do |own_stop|
        r = @stop_head[own_stop]
        while r != NONE
          unless reaches_own_or_blocked?(@parent[r], own, blocked)
            todo << r
            until todo.empty?
              q = todo.pop
              next unless allowed?(@size[q], @cities[q], limits)

              if @parent[q] != NONE && @stop_place[@start[q]] < @stop_place[@stop[q]]
                yield route_nodes(q), route_paths(q), @size[q], @cities[q]
              end
              next if @parent[q] != NONE && blocked[@stop[q]]

              child = @first_child[q]
              while child != NONE
                todo << child
                child = @next_sibling[child]
              end
            end
          end
          r = @next_end[r]
        end
      end
    end

    def too_small_for?(max_partial_routes)
      @failed.is_a?(TooManyRoutes) && max_partial_routes > @max_partial_routes
    end

    # After an unexpected error the network may be inconsistent: it is not used again.
    def fail!(error)
      @failed = Unsupported.new("failed before: #{error.message}")
    end

    private

    def reaches_own_or_blocked?(r, own, blocked)
      while r != NONE
        return true if own[@stop[r]]
        return true if @parent[r] != NONE && blocked[@stop[r]]

        r = @parent[r]
      end
      false
    end

    def allowed?(size, cities, limits)
      i = 0
      while i < limits.size
        return true if size <= limits[i][0] && cities <= limits[i][1]

        i += 1
      end
      false
    end

    def route_nodes(r)
      nodes = []
      while r != NONE
        nodes.unshift(@stop_node[@stop[r]])
        r = @parent[r]
      end
      nodes
    end

    def route_paths(r)
      steps = []
      while @parent[r] != NONE
        l = @link[r]
        steps.unshift(@link_a[l] == @stop[r] ? @link_paths[l].reverse : @link_paths[l])
        r = @parent[r]
      end
      steps
    end

    # -- the map -------------------------------------------------------------------

    def update_tiles
      changed = []
      index = 0
      while index < @hexes.size
        tile = @hexes[index].tile
        if !@seen_tile[index].equal?(tile) || @seen_rotation[index] != tile.rotation
          changed << index
          @seen_tile[index] = tile
          @seen_rotation[index] = tile.rotation
        end
        index += 1
      end
      return if changed.empty?

      changed.each { |i| update_stops(i) }
      follow_links(changed)
    end

    def update_stops(index)
      nodes = @hexes[index].tile.nodes
      raise Unsupported, 'too many stops in a tile' if nodes.size > PIECES_PER_HEX

      first = index * PIECES_PER_HEX
      inner = 0
      while inner < PIECES_PER_HEX
        place = first + inner
        node = nodes[inner]
        known = @stop_by_place[place]
        if known && node && @stop_size[known] == node.visit_cost && @stop_cities[known] == city_cost(node)
          @stop_node[known] = node
        elsif known || node
          remove_stop(known) if known
          add_stop(place, node) if node
        end
        inner += 1
      end
    end

    def city_cost(node)
      node.town? ? 0 : 1
    end

    # Replaces the links around the changed tiles. A link that still runs over the
    # same track keeps its routes, also if the tile below it was upgraded.
    def follow_links(changed)
      starts = {}
      visited = {}
      changed.each { |index| @hexes[index].tile.paths.each { |path| reach(path, starts, visited) } }
      @pieces = {}
      @changed_hexes = {}
      changed.each { |index| @changed_hexes[@hexes[index]] = true }
      found = {}
      starts.keys.sort.each do |place|
        s = @stop_by_place[place]
        @stop_node[s].paths.each { |path| follow(s, path, nil, [], [], found) unless path.ignore? }
      end

      old = {}
      changed.each { |index| (@hex_links[@hexes[index].id] || {}).each { |key, l| old[key] = l } }
      old.each { |key, l| remove_link(l) unless found.key?(key) }
      found.keys.sort.each do |key|
        fresh = found[key]
        known = @link_by_key[key]
        if known && @link_a_terminal[known] == fresh[3] && @link_b_terminal[known] == fresh[4]
          @link_paths[known] = fresh[2]
        else
          remove_link(known) if known
          add_link(key, *fresh)
        end
      end
    end

    def reach(path, starts, visited)
      return if visited.key?(path)

      visited[path] = true
      path.nodes.each { |node| starts[place_of(node)] = true }
      path.edges.each do |edge|
        neighbor = path.hex.neighbors[edge.num]
        next unless neighbor

        (neighbor.paths[path.hex.invert(edge.num)] || []).each { |other| reach(other, starts, visited) }
      end
    end

    def follow(start, path, entered_by, pieces, paths, found)
      check_supported(path)
      used = pieces_of(path)
      return if pieces.intersect?(used)

      pieces += used
      paths += [path]
      start_place = @stop_place[start]
      path.nodes.each do |node|
        next if node.equal?(@stop_node[start])
        next unless paths.any? { |step| @changed_hexes.key?(step.hex) }

        place = place_of(node)
        next if place < start_place

        key = "#{start_place}:#{place}:#{paths.map { |step| pieces_of(step).sort.join('.') }.join('/')}"
        found[key] ||= [start, @stop_by_place[place], paths, paths.first.terminal?,
                        paths.last.terminal?, pieces.sort]
      end
      path.edges.each do |edge|
        next if edge.num == entered_by
        next unless (neighbor = path.hex.neighbors[edge.num])

        side = path.hex.invert(edge.num)
        (neighbor.paths[side] || []).each { |other| follow(start, other, side, pieces, paths, found) }
      end
    end

    def place_of(node)
      (@hex_index[node.hex.id] * PIECES_PER_HEX) + node.tile.nodes.index(node)
    end

    def pieces_of(path)
      @pieces[path] ||= find_pieces(path)
    end

    def find_pieces(path)
      first = @hex_index[path.hex.id] * PIECES_PER_HEX
      return path.edges.map { |edge| first + edge.num } unless path.edges.empty?

      inner = path.tile.paths.select { |other| other.edges.empty? }.index(path)
      raise Unsupported, 'more than two tracks inside a tile' if SIDES + inner >= PIECES_PER_HEX

      [first + SIDES + inner]
    end

    def check_supported(path)
      raise Unsupported, 'junctions' if path.junction
      raise Unsupported, 'parallel track' if path.lanes.any? { |width, _| width != 1 }
      raise Unsupported, "#{path.track} track" unless path.track == :broad
    end

    # -- stops and links -----------------------------------------------------------

    def add_stop(place, node)
      s = @free_stops.empty? ? @stop_place.size : @free_stops.pop
      @stop_place[s] = place
      @stop_node[s] = node
      @stop_size[s] = node.visit_cost
      @stop_cities[s] = city_cost(node)
      @stop_links[s] = []
      @stop_head[s] = NONE
      @stop_by_place[place] = s
      store(NONE, NONE, s, node.visit_cost, city_cost(node))
    end

    def remove_stop(s)
      @stop_links[s].dup.each { |l| remove_link(l) }
      r = @stop_head[s]
      while r != NONE
        following = @next_end[r]
        drop(r)
        r = following
      end
      @stop_by_place.delete(@stop_place[s])
      @stop_node[s] = nil
      @stop_head[s] = NONE
      @free_stops << s
    end

    def add_link(key, a, b, paths, a_terminal, b_terminal, pieces)
      l = @free_links.empty? ? @link_key.size : @free_links.pop
      @link_key[l] = key
      @link_a[l] = a
      @link_b[l] = b
      @link_paths[l] = paths
      @link_a_terminal[l] = a_terminal
      @link_b_terminal[l] = b_terminal
      @link_pieces[l] = pieces
      @link_head[l] = NONE
      @link_by_key[key] = l
      @link_hexes[l] = paths.map { |path| path.hex.id }
      @link_hexes[l].each { |hex_id| (@hex_links[hex_id] ||= {})[key] = l }
      @stop_links[a] << l
      @stop_links[b] << l

      frontier = []
      ends = []
      r = @stop_head[a]
      while r != NONE
        ends << [r, b]
        r = @next_end[r]
      end
      r = @stop_head[b]
      while r != NONE
        ends << [r, a]
        r = @next_end[r]
      end
      ends.each do |pair|
        fresh = offer(pair[0], l, pair[1], nil)
        frontier << fresh if fresh != NONE
      end
      spread(frontier)
    end

    def remove_link(l)
      gone = []
      r = @link_head[l]
      while r != NONE
        gone << r
        r = @next_link[r]
      end
      gone.each { |q| drop(q) if @stop[q] != NONE }
      @link_by_key.delete(@link_key[l])
      @link_hexes[l].each { |hex_id| @hex_links[hex_id]&.delete(@link_key[l]) }
      @stop_links[@link_a[l]].delete(l)
      @stop_links[@link_b[l]].delete(l)
      @link_head[l] = NONE
      @link_key[l] = nil
      @link_paths[l] = nil
      @free_links << l
    end

    # Longer trains let routes grow that the old limits stopped.
    def allow(limits)
      added = []
      limits.each do |limit|
        covered = false
        i = 0
        while i < @limit_size.size
          covered = true if @limit_size[i] >= limit[0] && @limit_cities[i] >= limit[1]
          i += 1
        end
        added << limit if !covered && !added.include?(limit)
      end
      return if added.empty?

      old = @limit_size.zip(@limit_cities)
      added.each do |limit|
        @limit_size << limit[0]
        @limit_cities << limit[1]
      end
      frontier = []
      r = 0
      high = @parent.size
      while r < high
        if @stop[r] != NONE
          links = @stop_links[@stop[r]]
          i = 0
          while i < links.size
            l = links[i]
            there = @link_a[l] == @stop[r] ? @link_b[l] : @link_a[l]
            fresh = offer(r, l, there, old)
            frontier << fresh if fresh != NONE
            i += 1
          end
        end
        r += 1
      end
      spread(frontier)
    end

    def spread(frontier)
      until frontier.empty?
        current = frontier
        frontier = []
        i = 0
        while i < current.size
          r = current[i]
          links = @stop_links[@stop[r]]
          k = 0
          while k < links.size
            l = links[k]
            there = @link_a[l] == @stop[r] ? @link_b[l] : @link_a[l]
            fresh = offer(r, l, there, nil)
            frontier << fresh if fresh != NONE
            k += 1
          end
          i += 1
        end
      end
    end

    def terminal_at_end?(r)
      l = @link[r]
      return false if l == NONE

      @link_a[l] == @stop[r] ? @link_a_terminal[l] : @link_b_terminal[l]
    end

    # The neighbour takes the route if its stop and track are free and a limit allows
    # it. Routes that the limits in `known` allow exist already.
    def offer(r, l, there, known)
      return NONE if terminal_at_end?(r)

      size = @size[r] + @stop_size[there]
      cities = @cities[r] + @stop_cities[there]
      return NONE unless allowed_by_limits?(size, cities)
      return NONE if known && allowed?(size, cities, known)

      pieces = @link_pieces[l]
      step = r
      while step != NONE
        return NONE if @stop[step] == there

        other = @link[step]
        return NONE if other != NONE && shares_piece?(pieces, @link_pieces[other])

        step = @parent[step]
      end
      store(r, l, there, size, cities)
    end

    def allowed_by_limits?(size, cities)
      i = 0
      while i < @limit_size.size
        return true if size <= @limit_size[i] && cities <= @limit_cities[i]

        i += 1
      end
      false
    end

    def shares_piece?(a, b)
      i = 0
      while i < a.size
        j = 0
        while j < b.size
          return true if a[i] == b[j]

          j += 1
        end
        i += 1
      end
      false
    end

    def store(parent, l, there, size, cities)
      raise TooManyRoutes, "more than #{@max_partial_routes} partial routes" if @partial_routes >= @max_partial_routes

      r = @free.empty? ? @parent.size : @free.pop
      @parent[r] = parent
      @stop[r] = there
      @link[r] = l
      @size[r] = size
      @cities[r] = cities
      @first_child[r] = NONE
      @start[r] = parent == NONE ? there : @start[parent]
      if parent == NONE
        @next_sibling[r] = @prev_sibling[r] = @next_link[r] = @prev_link[r] = NONE
      else
        link_in(r, @first_child[parent], :sibling)
        @first_child[parent] = r
        link_in(r, @link_head[l], :link)
        @link_head[l] = r
      end
      link_in(r, @stop_head[there], :end)
      @stop_head[there] = r
      @partial_routes += 1
      r
    end

    def link_in(r, head, list)
      case list
      when :sibling
        @next_sibling[r] = head
        @prev_sibling[r] = NONE
        @prev_sibling[head] = r if head != NONE
      when :link
        @next_link[r] = head
        @prev_link[r] = NONE
        @prev_link[head] = r if head != NONE
      else
        @next_end[r] = head
        @prev_end[r] = NONE
        @prev_end[head] = r if head != NONE
      end
    end

    # Removes a partial route and every route grown from it.
    def drop(root)
      parent = @parent[root]
      if parent != NONE
        before = @prev_sibling[root]
        after = @next_sibling[root]
        if before == NONE
          @first_child[parent] = after
        else
          @next_sibling[before] = after
        end
        @prev_sibling[after] = before if after != NONE
      end
      todo = [root]
      until todo.empty?
        r = todo.pop
        child = @first_child[r]
        while child != NONE
          todo << child
          child = @next_sibling[child]
        end
        unlink_end(r)
        unlink_link(r) if @link[r] != NONE
        @stop[r] = NONE
        @parent[r] = NONE
        @link[r] = NONE
        @first_child[r] = NONE
        @free << r
        @partial_routes -= 1
      end
    end

    def unlink_end(r)
      before = @prev_end[r]
      after = @next_end[r]
      if before == NONE
        @stop_head[@stop[r]] = after
      else
        @next_end[before] = after
      end
      @prev_end[after] = before if after != NONE
    end

    def unlink_link(r)
      before = @prev_link[r]
      after = @next_link[r]
      if before == NONE
        @link_head[@link[r]] = after
      else
        @next_link[before] = after
      end
      @prev_link[after] = before if after != NONE
    end
  end
end
