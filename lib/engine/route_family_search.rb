# frozen_string_literal: true

require_relative 'game_error'
require_relative 'route'

module Engine
  class RouteFamilySearch
    LOWER_BOUND_FACTORS = [1.0, 0.9, 0.75, 0.5, 0.0].freeze
    LOWER_BOUND_CANDIDATES = 200
    LOWER_BOUND_STARTS = 10
    LOWER_BOUND_CHECKS = 1000

    def initialize(game, corporation)
      @game = game
      @corporation = corporation
      @phase = game.phase
      graph = game.graph_for_entity(corporation)
      @walk_corporation = graph.no_blocking? ? nil : corporation
      @nodes = graph.connected_nodes(corporation).keys
      @cities = @nodes.reject { |node| node.town? || node.junction? }
      @bypasses = @walk_corporation ? @game.route_blocked_city_bypasses : 0
      @bypassed = 0
      @blocked = {}
      @legs = {}
      @tails = {}
      @revenues = {}
      @leg_count = 0
      @leg_values = {}
      @sorted_legs = {}
      @reversed_tails = {}
      @evaluated = {}
      @best_towns = {}
      @best_hexes = {}
      @bounds = {}
      @families = {}
      collect_legs
    end

    def train_connections(trains)
      singles = trains.map { |train| best_revenue(train) }
      total = singles.sum
      LOWER_BOUND_FACTORS.each_with_index do |factor, step|
        thresholds = factor_thresholds(singles, factor)
        found = []
        trains.each_with_index { |train, index| found << routes_over(train, thresholds[index]) }
        lower = lower_bound(found)
        needed = singles.map { |single| [lower - (total - single), 1].max }
        next unless final_thresholds?(needed, thresholds, singles, step)

        result = {}
        trains.each_with_index do |train, index|
          entries = needed[index] < thresholds[index] ? routes_over(train, needed[index]) : found[index]
          result[train] = entries.select { |entry| entry[:revenue] >= needed[index] }.map { |entry| entry[:connection] }
        end
        return result
      end
    end

    def factor_thresholds(singles, factor)
      singles.map { |single| [(single * factor).floor, 1].max }
    end

    def final_thresholds?(needed, thresholds, singles, step)
      return true if step == LOWER_BOUND_FACTORS.size - 1

      following = factor_thresholds(singles, LOWER_BOUND_FACTORS[step + 1])
      index = 0
      while index < needed.size
        return false if needed[index] < thresholds[index] && needed[index] < following[index]

        index += 1
      end
      true
    end

    def best_revenue(train)
      best = 0
      each_member(train, nil) { |entry| best = entry[:revenue] if entry[:revenue] > best }
      best
    end

    def routes_over(train, threshold)
      found = {}
      each_member(train, threshold) { |entry| found[entry[:key]] ||= entry }
      found.values
    end

    private

    def collect_legs
      known = {}
      @nodes.each { |node| known[node] = true }
      index = 0
      while index < @cities.size
        city = @cities[index]
        index += 1
        collect_city_legs(city)
        next if @bypasses.zero?

        @legs[city].each_key { |node| add_bypassed_node(node, known) }
        @tails[city].each { |tail| tail[:towns].each { |town| add_bypassed_node(town, known) } }
        @legs[city].each_value { |legs| legs.each { |leg| leg[:towns].each { |town| add_bypassed_node(town, known) } } }
      end
    end

    def add_bypassed_node(node, known)
      return if known[node]

      known[node] = true
      @nodes << node
      @cities << node unless node.town?
    end

    def collect_city_legs(city)
      legs = @legs[city] = {}
      tails = @tails[city] = []
      city.walk(corporation: @walk_corporation, skip_paths: {}) do |path, visited_paths, _|
        towns = []
        ended = nil
        new_town = false
        seen = { city => true }
        visited_paths.each_key do |visited|
          visited.nodes.each do |node|
            next if seen[node] || node.junction?

            seen[node] = true
            if node.town?
              towns << node
              new_town = visited.equal?(path)
            else
              ended = node
            end
          end
        end
        if ended
          (legs[ended] ||= []) << leg(visited_paths.keys, towns)
          next :abort
        end
        tails << leg(visited_paths.keys, towns) if new_town
        nil
      end
    end

    def leg(paths, towns)
      @leg_count += 1
      { id: @leg_count, paths: paths, towns: towns, keys: track_keys(paths), hexes: paths.map(&:hex).uniq }
    end

    def off_center_town?(town, edge)
      return false if !edge.edge? || !town.town?

      preferred = town.tile.preferred_city_town_edges[town]
      !preferred.nil? && preferred != edge.num
    end

    def track_keys(paths)
      keys = []
      paths.each do |path|
        next if !path.path? || @game.shared_track?(path)

        keys << "#{path.hex.id}:#{path.a.num}:#{path.lanes[0][1]}" if path.a.edge?
        keys << "#{path.hex.id}:#{path.b.num}:#{path.lanes[1][1]}" if path.b.edge?
        keys << "#{path.hex.id}:#{path.a.object_id}:#{path.lanes[0][1]}" if off_center_town?(path.a, path.b)
        keys << "#{path.hex.id}:#{path.b.object_id}:#{path.lanes[1][1]}" if off_center_town?(path.b, path.a)
        keys << "#{path.hex.id}:#{path.object_id}" if path.nodes.size > 1
      end
      keys.uniq
    end

    def revenue(node, train)
      revenues = @revenues[train.name] ||= {}
      revenues[node] ||= node.route_revenue(@phase, train) + @game.route_stop_bonus_bound(@corporation, train, node)
    end

    def leg_value(leg, train)
      values = @leg_values[train.name] ||= {}
      values[leg[:id]] ||= towns_value(leg, train) + hexes_value(leg, train)
    end

    def sorted_legs(legs, train)
      cache = @sorted_legs[train.name] ||= {}
      cache[legs.object_id.to_s] ||= legs.sort_by { |leg| -leg_value(leg, train) }
    end

    def reversed_tails(city)
      @reversed_tails[city] ||= @tails[city].map { |leg| leg.merge(paths: leg[:paths].reverse) }
    end

    def towns_value(leg, train)
      sum = 0
      leg[:towns].each { |town| sum += revenue(town, train) }
      sum
    end

    def hexes_value(leg, train)
      sum = 0
      leg[:hexes].each { |hex| sum += @game.route_hex_bonus_bound(@corporation, train, hex) }
      sum
    end

    def best_hexes(legs, train)
      cache = @best_hexes[train.name] ||= {}
      cache[legs.object_id.to_s] ||= legs.map { |leg| hexes_value(leg, train) }.max || 0
    end

    def best_towns(legs, train)
      cache = @best_towns[train.name] ||= {}
      cache[legs.object_id.to_s] ||= most_towns_revenue(legs, train)
    end

    def most_towns_revenue(legs, train)
      best = 0
      legs.each do |leg|
        sum = towns_value(leg, train)
        best = sum if sum > best
      end
      best
    end

    def tail_bound(tails, train)
      best_towns(tails, train) + best_hexes(tails, train)
    end

    def limit(train)
      @game.route_automaton_limit(train)
    end

    def bound(train, value, first, last)
      bounds = @bounds[train.name] ||= {}
      ends = bounds[first] ||= {}
      multiplier, bonus = ends[last] ||= @game.route_revenue_bound(@corporation, train, first, last)
      (value * multiplier) + bonus
    end

    def each_member(train, threshold)
      best = 0
      families = families_for(train)
      index = 0
      while index < families.size
        family = families[index]
        index += 1
        floor = threshold || (best + 1)
        break if family[:bound] < floor

        expand(train, family, threshold, best) do |entry|
          best = entry[:revenue] if entry[:revenue] > best
          entry[:bypasses] = family[:bypasses]
          yield entry
        end
      end
    end

    def families_for(train)
      @families[train.name] ||= begin
        families = []
        size, max_cities = limit(train)
        best_town = 0
        @nodes.each { |node| best_town = [best_town, revenue(node, train)].max if node.town? }
        @cities.each do |city|
          add_families(train, [city], revenue(city, train), [0, 0], city.tokened_by?(@corporation), size, max_cities,
                       best_town, families)
        end
        families.sort_by { |family| -family[:bound] }
      end
    end

    def add_families(train, seq, sum, extras, tokened, size, max_cities, best_town, families)
      towns, hexes = extras
      towns = [towns, (size - seq.size) * best_town].min unless size == Float::INFINITY
      if tokened && (seq.size == 1 || seq[0].object_id < seq[-1].object_id)
        first = seq[0]
        last = seq[-1]
        value = sum + towns + hexes
        add_family(train, seq, value, nil, nil, families)
        last_tails = @tails[last] || []
        first_tails = @tails[first] || []
        last_bypass = seq.size > 1 && blocked?(last) ? 1 : 0
        first_bypass = blocked?(first) ? 1 : 0
        last_tail = !last_tails.empty? && !last.offboard? && @bypassed + last_bypass <= @bypasses
        first_tail = seq.size > 1 && !first_tails.empty? && !first.offboard? && @bypassed + first_bypass <= @bypasses
        add_family(train, seq, value + tail_bound(last_tails, train), nil, last, families) if last_tail
        add_family(train, seq, value + tail_bound(first_tails, train), first, nil, families) if first_tail
        if first_tail && last_tail && @bypassed + first_bypass + last_bypass <= @bypasses
          add_family(train, seq, value + tail_bound(first_tails, train) + tail_bound(last_tails, train), first, last,
                     families)
        end
      end
      return if seq.size >= max_cities

      last = seq[-1]
      bypass = seq.size > 1 && blocked?(last) ? 1 : 0
      return if seq.size > 1 && last.offboard?
      return if @bypassed + bypass > @bypasses

      @bypassed += bypass
      (@legs[last] || {}).each do |node, legs|
        next if seq.include?(node)

        seq << node
        add_families(train, seq, sum + revenue(node, train), [towns + best_towns(legs, train), hexes + best_hexes(legs, train)],
                     tokened || node.tokened_by?(@corporation), size, max_cities, best_town, families)
        seq.pop
      end
      @bypassed -= bypass
    end

    def blocked?(node)
      @blocked.fetch(node) { @blocked[node] = !@walk_corporation.nil? && @game.route_city_blocked?(node, @walk_corporation) }
    end

    def add_family(train, seq, value, start_tail, end_tail, families)
      bypasses = @bypassed
      bypasses += 1 if start_tail && blocked?(seq[0])
      bypasses += 1 if end_tail && seq.size > 1 && blocked?(seq[-1])
      families << {
        bound: bound(train, value, seq[0], seq[-1]),
        seq: seq.dup,
        start_tail: start_tail,
        end_tail: end_tail,
        bypasses: bypasses,
      }
    end

    def expand(train, family, threshold, best, &block)
      seq = family[:seq]
      if seq.size == 1 && !family[:start_tail] && !family[:end_tail]
        city = seq[0]
        evaluate(train, [{ left: city, right: nil, chain: { nodes: [city, nil], paths: [] } }], city.object_id.to_s, &block)
        return
      end

      parts = []
      parts << sorted_legs(reversed_tails(family[:start_tail]), train) if family[:start_tail]
      index = 1
      while index < seq.size
        parts << sorted_legs(@legs[seq[index - 1]][seq[index]], train)
        index += 1
      end
      parts << sorted_legs(@tails[family[:end_tail]], train) if family[:end_tail]

      cities = 0
      seq.each { |city| cities += revenue(city, train) }
      remaining = Array.new(parts.size + 1, 0)
      (parts.size - 1).downto(0) { |part| remaining[part] = remaining[part + 1] + tail_bound(parts[part], train) }
      state = {
        train: train,
        seq: seq,
        parts: parts,
        cities: cities,
        remaining: remaining,
        threshold: threshold,
        best: best,
        size: limit(train)[0],
        used: {},
        towns: {},
        paths: [],
      }
      choose(state, 0, 0, &block)
    end

    def choose(state, part, towns, &block)
      seq = state[:seq]
      return if state[:size] != Float::INFINITY && seq.size + state[:towns].size > state[:size]

      upper = bound(state[:train], state[:cities] + towns + state[:remaining][part], seq[0], seq[-1])
      return if state[:threshold] ? upper < state[:threshold] : upper <= state[:best]

      if part == state[:parts].size
        paths = state[:paths]
        evaluate(state[:train], connection(paths), path_key(paths)) do |entry|
          state[:best] = entry[:revenue] if entry[:revenue] > state[:best]
          yield(entry)
        end
        return
      end

      legs = state[:parts][part]
      index = 0
      while index < legs.size
        leg = legs[index]
        index += 1
        value = towns + leg_value(leg, state[:train])
        upper = bound(state[:train], state[:cities] + value + state[:remaining][part + 1], seq[0], seq[-1])
        break if state[:threshold] ? upper < state[:threshold] : upper <= state[:best]
        next if conflicts?(state, leg)

        leg[:keys].each { |key| state[:used][key] = true }
        leg[:towns].each { |town| state[:towns][town] = true }
        added = leg[:paths].size
        state[:paths].concat(leg[:paths])
        choose(state, part + 1, value, &block)
        state[:paths].pop(added)
        leg[:keys].each { |key| state[:used].delete(key) }
        leg[:towns].each { |town| state[:towns].delete(town) }
      end
    end

    def conflicts?(state, leg)
      used = state[:used]
      keys = leg[:keys]
      index = 0
      while index < keys.size
        return true if used[keys[index]]

        index += 1
      end
      towns = state[:towns]
      leg_towns = leg[:towns]
      index = 0
      while index < leg_towns.size
        return true if towns[leg_towns[index]]

        index += 1
      end
      false
    end

    def path_key(paths)
      paths.map(&:object_id).sort.join(',')
    end

    def evaluate(train, connection, key)
      evaluated = @evaluated[train.name] ||= {}
      result = evaluated[key] ||= revenue_and_keys(train, connection)
      return unless result[:revenue]

      yield({ key: key, train: train, connection: connection, revenue: result[:revenue], keys: result[:keys] })
    end

    def revenue_and_keys(train, connection)
      route = Engine::Route.new(@game, @phase, train, connection_data: connection)
      route.routes = [route]
      { revenue: route.revenue(suppress_check_route_combination: true), keys: track_keys(route.paths) }
    rescue GameError
      { revenue: nil }
    end

    def connection(paths)
      chains = []
      chain = []
      left = nil
      right = nil
      last_left = nil
      last_right = nil
      paths.each do |path|
        if path.path?
          chain << path
          a, b = path.nodes
          next if !a && !b

          if a && b
            if a == last_left || b == last_right
              left = b
              right = a
            else
              left = a
              right = b
            end
          elsif !left
            left = a || b
            next
          else
            right = a || b
          end
          chains << { nodes: [left, right], paths: chain }
          last_left = left
          last_right = right
          left = nil
          right = nil
          chain = []
        else
          chain = []
          left = nil
          right = nil
          chains << path.chain
          last_left, last_right = path.nodes
        end
      end
      chains.map { |chain_data| { left: chain_data[:nodes][0], right: chain_data[:nodes][1], chain: chain_data } }
    end

    def lower_bound(found)
      order = (0...found.size).sort_by { |index| -(found[index].map { |entry| entry[:revenue] }.max || 0) }
      best = 0
      order.each do |first|
        rest = order - [first]
        starts = found[first].sort_by { |entry| -entry[:revenue] }
        tried = 0
        while tried < starts.size && tried < LOWER_BOUND_STARTS
          best = [best, greedy_revenue(found, rest, starts[tried]) || 0].max
          tried += 1
        end
      end
      best_combination(found, best)
    end

    def best_combination(found, floor)
      lists = found.map { |entries| entries.sort_by { |entry| -entry[:revenue] } }
      tops = lists.map { |entries| entries.empty? ? 0 : entries[0][:revenue] }
      rest = Array.new(lists.size + 1, 0)
      (lists.size - 1).downto(0) { |index| rest[index] = rest[index + 1] + tops[index] }
      search = { lists: lists, rest: rest, best: floor, budget: LOWER_BOUND_CHECKS, chosen: [], used: {} }
      search_combination(search, 0, 0, 0)
      search[:best]
    end

    def search_combination(search, index, sum, bypasses)
      return if search[:budget] <= 0

      if index == search[:lists].size
        return if search[:chosen].empty?

        search[:budget] -= 1
        value = combination_revenue(search[:chosen])
        search[:best] = value if value && value > search[:best]
        return
      end

      entries = search[:lists][index]
      position = 0
      while position < entries.size
        entry = entries[position]
        position += 1
        break if sum + entry[:revenue] + search[:rest][index + 1] <= search[:best]
        next if bypasses + entry[:bypasses] > @bypasses
        next if entry[:keys].any? { |key| search[:used][key] }

        entry[:keys].each { |key| search[:used][key] = true }
        search[:chosen] << entry
        search_combination(search, index + 1, sum + entry[:revenue], bypasses + entry[:bypasses])
        search[:chosen].pop
        entry[:keys].each { |key| search[:used].delete(key) }
      end
      search_combination(search, index + 1, sum, bypasses) if sum + search[:rest][index + 1] > search[:best]
    end

    def greedy_revenue(found, rest, first)
      used = {}
      chosen = [first]
      first[:keys].each { |key| used[key] = true }
      rest.each do |index|
        partner = best_partner(found[index], used, chosen)
        next unless partner

        partner[:keys].each { |key| used[key] = true }
        chosen << partner
      end
      combination_revenue(chosen)
    end

    def best_partner(entries, used, chosen)
      candidates = entries.reject { |entry| entry[:keys].any? { |key| used[key] } }.sort_by { |entry| -entry[:revenue] }
      tried = 0
      while tried < candidates.size && tried < LOWER_BOUND_CANDIDATES
        return candidates[tried] if combination_revenue(chosen + [candidates[tried]])

        tried += 1
      end
      candidates.first
    end

    def combination_revenue(entries)
      routes = entries.map { |entry| Engine::Route.new(@game, @phase, entry[:train], connection_data: entry[:connection]) }
      routes.each { |route| route.routes = routes }
      routes.each(&:revenue)
      @game.routes_revenue(routes)
    rescue GameError
      nil
    end
  end
end
