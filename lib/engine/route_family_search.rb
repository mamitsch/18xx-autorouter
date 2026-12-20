# frozen_string_literal: true

require_relative 'game_error'
require_relative 'route'

module Engine
  class RouteFamilySearch
    LOWER_BOUND_FACTORS = [1.0, 0.9, 0.75, 0.5, 0.0].freeze
    FIRST_FAMILIES = 500

    def initialize(game, corporation)
      @game = game
      @corporation = corporation
      @phase = game.phase
      graph = game.graph_for_entity(corporation)
      @walk_corporation = graph.no_blocking? ? nil : corporation
      @nodes = graph.connected_nodes(corporation).keys
      @cities = @nodes.reject { |node| node.town? || node.junction? }
      @legs = {}
      @tails = {}
      @revenues = {}
      @evaluated = {}
      @best_towns = {}
      @bounds = {}
      @families = {}
      collect_legs
    end

    def train_connections(trains)
      singles = trains.map { |train| best_revenue(train) }
      total = singles.sum
      LOWER_BOUND_FACTORS.each do |factor|
        thresholds = singles.map { |single| [(single * factor).floor, 1].max }
        found = []
        trains.each_with_index { |train, index| found << routes_over(train, thresholds[index]) }
        lower = lower_bound(found)
        needed = singles.map { |single| [lower - (total - single), 1].max }
        enough = true
        needed.each_with_index { |need, index| enough = false if need < thresholds[index] }
        next if !enough && !factor.zero?

        found = trains.each_with_index.map { |train, index| routes_over(train, needed[index]) } unless enough
        result = {}
        trains.each_with_index do |train, index|
          result[train] = found[index].select { |entry| entry[:revenue] >= needed[index] }.map { |entry| entry[:connection] }
        end
        return result
      end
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
      @cities.each do |city|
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
    end

    def leg(paths, towns)
      { paths: paths, towns: towns, keys: track_keys(paths) }
    end

    def track_keys(paths)
      keys = []
      paths.each do |path|
        next unless path.path?

        keys << "#{path.hex.id}:#{path.a.num}:#{path.lanes[0][1]}" if path.a.edge?
        keys << "#{path.hex.id}:#{path.b.num}:#{path.lanes[1][1]}" if path.b.edge?
      end
      keys.uniq
    end

    def revenue(node, train)
      revenues = @revenues[train.name] ||= {}
      revenues[node] ||= node.route_revenue(@phase, train)
    end

    def towns_revenue(towns, train)
      sum = 0
      towns.each { |town| sum += revenue(town, train) }
      sum
    end

    def best_towns(legs, train)
      cache = @best_towns[train.name] ||= {}
      cache[legs.object_id.to_s] ||= most_towns_revenue(legs, train)
    end

    def most_towns_revenue(legs, train)
      best = 0
      legs.each do |leg|
        sum = towns_revenue(leg[:towns], train)
        best = sum if sum > best
      end
      best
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
          add_families(train, [city], revenue(city, train), 0, city.tokened_by?(@corporation), size, max_cities, best_town,
                       families)
        end
        families.sort_by { |family| -family[:bound] }
      end
    end

    def add_families(train, seq, sum, towns, tokened, size, max_cities, best_town, families)
      if tokened && (seq.size == 1 || seq[0].object_id < seq[-1].object_id)
        first = seq[0]
        last = seq[-1]
        towns = [towns, (size - seq.size) * best_town].min unless size == Float::INFINITY
        add_family(train, seq, sum + towns, nil, nil, families)
        last_tails = @tails[last] || []
        first_tails = @tails[first] || []
        last_tail = !last_tails.empty? && !last.offboard?
        first_tail = seq.size > 1 && !first_tails.empty? && !first.offboard?
        add_family(train, seq, sum + towns + best_towns(last_tails, train), nil, last, families) if last_tail
        add_family(train, seq, sum + towns + best_towns(first_tails, train), first, nil, families) if first_tail
        if first_tail && last_tail
          add_family(train, seq, sum + towns + best_towns(first_tails, train) + best_towns(last_tails, train), first, last,
                     families)
        end
      end
      return if seq.size >= max_cities

      last = seq[-1]
      return if seq.size > 1 && (last.offboard? || (@walk_corporation && last.blocks?(@walk_corporation)))

      (@legs[last] || {}).each do |node, legs|
        next if seq.include?(node)

        seq << node
        add_families(train, seq, sum + revenue(node, train), towns + best_towns(legs, train),
                     tokened || node.tokened_by?(@corporation), size, max_cities, best_town, families)
        seq.pop
      end
    end

    def add_family(train, seq, value, start_tail, end_tail, families)
      families << { bound: bound(train, value, seq[0], seq[-1]), seq: seq.dup, start_tail: start_tail, end_tail: end_tail }
    end

    def expand(train, family, threshold, best, &block)
      seq = family[:seq]
      if seq.size == 1 && !family[:start_tail] && !family[:end_tail]
        city = seq[0]
        evaluate(train, [{ left: city, right: nil, chain: { nodes: [city, nil], paths: [] } }], city.object_id.to_s, &block)
        return
      end

      parts = []
      parts << @tails[family[:start_tail]].map { |leg| leg.merge(paths: leg[:paths].reverse) } if family[:start_tail]
      index = 1
      while index < seq.size
        parts << @legs[seq[index - 1]][seq[index]]
        index += 1
      end
      parts << @tails[family[:end_tail]] if family[:end_tail]

      cities = 0
      seq.each { |city| cities += revenue(city, train) }
      remaining = Array.new(parts.size + 1, 0)
      (parts.size - 1).downto(0) { |part| remaining[part] = remaining[part + 1] + best_towns(parts[part], train) }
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

      state[:parts][part].each do |leg|
        next if conflicts?(state, leg)

        leg[:keys].each { |key| state[:used][key] = true }
        leg[:towns].each { |town| state[:towns][town] = true }
        added = leg[:paths].size
        state[:paths].concat(leg[:paths])
        choose(state, part + 1, towns + towns_revenue(leg[:towns], state[:train]), &block)
        state[:paths].pop(added)
        leg[:keys].each { |key| state[:used].delete(key) }
        leg[:towns].each { |town| state[:towns].delete(town) }
      end
    end

    def conflicts?(state, leg)
      used = state[:used]
      towns = state[:towns]
      conflict = false
      leg[:keys].each { |key| conflict = true if used[key] }
      leg[:towns].each { |town| conflict = true if towns[town] }
      conflict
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
      used = {}
      chosen = []
      order.each do |index|
        best = nil
        found[index].each do |entry|
          next if best && entry[:revenue] <= best[:revenue]

          conflict = false
          entry[:keys].each { |key| conflict = true if used[key] }
          best = entry unless conflict
        end
        next unless best

        best[:keys].each { |key| used[key] = true }
        chosen << best
      end
      combination_revenue(chosen)
    end

    def combination_revenue(entries)
      routes = entries.map { |entry| Engine::Route.new(@game, @phase, entry[:train], connection_data: entry[:connection]) }
      routes.each { |route| route.routes = routes }
      routes.each(&:revenue)
      @game.routes_revenue(routes)
    rescue GameError
      0
    end
  end
end
