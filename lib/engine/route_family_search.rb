# frozen_string_literal: true

require_relative 'game_error'
require_relative 'route'

module Engine
  class RouteFamilySearch
    class BoundExceeded < StandardError; end

    LOWER_BOUND_FACTORS = [1.0, 0.9, 0.75, 0.5, 0.0].freeze
    LOWER_BOUND_CANDIDATES = 200
    LOWER_BOUND_STARTS = 10
    LOWER_BOUND_CHECKS = 1000
    FAMILY_STEP_NODES = 2000
    FAMILY_FRAME = 7
    FRAME_CHILDREN = 0
    FRAME_INDEX = 1
    FRAME_SUM = 2
    FRAME_TOWNS = 3
    FRAME_HEXES = 4
    FRAME_TOKENED = 5
    FRAME_BYPASS = 6
    FAMILY_PAGE_SIZE = 50_000

    def initialize(game, corporation)
      @game = game
      @corporation = corporation
      @phase = game.phase
      graph = game.graph_for_entity(corporation)
      @walk_corporation = graph.no_blocking? ? nil : corporation
      @nodes = graph.connected_nodes(corporation).keys
      @cities = @nodes.reject { |node| town_stop?(node) || node.junction? }
      @bypasses = @walk_corporation ? @game.auto_router_blocked_city_bypasses : 0
      @bypassed = 0
      @blocked = {}
      @tokened = {}
      @legs = {}
      @tails = {}
      @revenues = {}
      @leg_count = 0
      @leg_values = {}
      @leg_hex_values = {}
      @town_caps = {}
      @town_revenues = {}
      @sorted_legs = {}
      @reversed_tails = {}
      @evaluated = {}
      @best_towns = {}
      @best_hexes = {}
      @bounds = {}
      @families = {}
      @known = {}
      @train_keys = {}
      @leg_lists = {}
      @joinable = {}
      @train_groups = {}
      @limits = {}
      @nodes.each { |node| @known[node] = true }
      @leg_index = 0
    end

    def train_connections(trains)
      start(trains)
      nil until step!
      @result
    end

    def start(trains)
      @trains = trains
      @family_trains = trains.uniq { |train| train_key(train) }
      @family_train = 0
      @page = nil
      @family_stack = []
      @best_entries = Array.new(trains.size)
      @scans = nil
      @factor = 0
      @combination_bonus = @game.auto_router_combination_bonus_bound(@corporation, trains)
      @result = nil
      @stage = :legs
    end

    def step!
      case @stage
      when :legs then step_legs
      when :families then step_families
      when :singles, :factor, :final then @page ? step_page : step_scans
      end
      !@result.nil?
    end

    attr_reader :result

    def combining?
      @stage == :factor || @stage == :final
    end

    def partial_result
      result = {}
      @trains.each_with_index do |train, index|
        entries = {}
        best = @best_entries[index]
        entries[best[:key]] = best if best
        @scans[index][:found]&.each { |key, entry| entries[key] ||= entry } if @scans && @stage != :singles
        result[train] = entries.values.map { |entry| entry[:connection] }
      end
      result
    end

    def best_connections
      result = {}
      @trains.each_with_index do |train, index|
        result[train] = @best_entries[index][:connection] if @best_entries[index]
      end
      result
    end

    private

    def train_key(train)
      @train_keys[train] ||= "#{train.name}:#{train.owner&.object_id}"
    end

    def step_legs
      if @leg_index >= @cities.size
        @stage = :families
        return
      end

      city = @cities[@leg_index]
      @leg_index += 1
      collect_city_legs(city)
      @legs[city].each_key { |node| add_known_node(node) }
      @tails[city].each { |tail| tail[:towns].each { |town| add_known_node(town) } }
      @legs[city].each_value { |legs| legs.each { |leg| leg[:towns].each { |town| add_known_node(town) } } }
    end

    def step_families
      return step_page if @page

      if @family_train >= @family_trains.size
        start_scans(:singles, Array.new(@trains.size))
        return
      end

      train = @family_trains[@family_train]
      @family_train += 1
      @families[train_key(train)] = { bounds: [], buckets: {}, low: Float::INFINITY, complete: false }
      start_page(train)
    end

    def start_page(train)
      families = @families[train_key(train)]
      @page = {
        train: train,
        families: families,
        high: families[:low],
        low: -Float::INFINITY,
        buckets: {},
        count: 0,
        city: 0,
      }
      @family_stack = []
    end

    def step_page
      return continue_families unless @family_stack.empty?

      page = @page
      if page[:city] >= @cities.size
        finish_page(page)
        return
      end

      city = @cities[page[:city]]
      page[:city] += 1
      @family_seq = [city]
      push_family_frame(page[:train], revenue(city, page[:train]), 0, 0, tokened?(city))
    end

    def finish_page(page)
      families = page[:families]
      page[:buckets].keys.sort.reverse_each do |bound|
        families[:bounds] << bound
        families[:buckets][bound] = page[:buckets][bound]
      end
      families[:low] = page[:low]
      families[:complete] = page[:low] == -Float::INFINITY
      @page = nil
    end

    def store_family(family)
      page = @page
      bound = family[:bound]
      return if bound <= page[:low] || bound > page[:high]

      (page[:buckets][bound] ||= []) << family
      page[:count] += 1
      drop_lowest_bucket(page) while page[:count] > FAMILY_PAGE_SIZE && page[:buckets].size > 1
    end

    def drop_lowest_bucket(page)
      lowest = page[:buckets].keys.min
      page[:count] -= page[:buckets].delete(lowest).size
      page[:low] = lowest
    end

    def continue_families
      train = @page[:train]
      stack = @family_stack
      budget = FAMILY_STEP_NODES
      while budget.positive? && !stack.empty?
        top = stack.size - FAMILY_FRAME
        children = stack[top + FRAME_CHILDREN]
        index = stack[top + FRAME_INDEX]
        if index >= children.size
          @bypassed -= stack[top + FRAME_BYPASS]
          stack.pop(FAMILY_FRAME)
          @family_seq.pop
          next
        end

        node, legs = children[index]
        stack[top + FRAME_INDEX] = index + 1
        next if @family_seq.include?(node)
        next if @family_seq.size > 1 && !joinable?(@family_seq[-2], @family_seq[-1], node)

        budget -= 1
        @family_seq << node
        push_family_frame(train,
                          stack[top + FRAME_SUM] + revenue(node, train),
                          stack[top + FRAME_TOWNS] + best_towns(legs, train),
                          stack[top + FRAME_HEXES] + best_hexes(legs, train),
                          stack[top + FRAME_TOKENED] || tokened?(node))
      end
    end

    def push_family_frame(train, sum, towns, hexes, tokened)
      seq = @family_seq
      seq_visits = visits(seq)
      cities = limit(train)[:cities]
      if seq_visits > cities
        seq.pop
        return
      end

      add_families(train, seq, sum, [towns, hexes]) if tokened && (seq.size == 1 || seq[0].object_id < seq[-1].object_id)
      last = seq[-1]
      bypass = seq.size > 1 && blocked?(last) ? 1 : 0
      if (seq_visits == cities && !free_cities?) || (seq.size > 1 && last.offboard?) || @bypassed + bypass > @bypasses
        seq.pop
        return
      end

      @bypassed += bypass
      @family_stack.push(leg_list(last), 0, sum, towns, hexes, tokened, bypass)
    end

    def joinable?(first, middle, last)
      cache = (@joinable[first] ||= {})[middle] ||= {}
      return cache[last] if cache.key?(last)

      cache[last] = compatible_legs?(@legs[first][middle], @legs[middle][last])
    end

    def compatible_legs?(incoming, outgoing)
      state = { used: {}, towns: {} }
      incoming.each do |leg|
        leg[:keys].each { |key| state[:used][key] = true }
        leg[:towns].each { |town| state[:towns][town] = true }
        found = outgoing.find { |other| !conflicts?(state, other) }
        state[:used].clear
        state[:towns].clear
        return true if found
      end
      false
    end

    def leg_list(node)
      @leg_lists[node] ||= (@legs[node] || {}).to_a
    end

    def start_scans(stage, thresholds)
      @stage = stage
      @scan_index = 0
      @scans = @trains.each_with_index.map do |train, index|
        {
          train: train,
          train_index: index,
          threshold: thresholds[index],
          bucket: 0,
          index: 0,
          best: 0,
          found: thresholds[index] && {},
        }
      end
    end

    def step_scans
      scan = @scans[@scan_index]
      return if scan && !scan_step(scan)

      @scan_index += 1
      scans_finished if @scan_index >= @scans.size
    end

    def scan_step(scan)
      train = scan[:train]
      families = @families[train_key(train)]
      bounds = families[:bounds]
      floor = scan[:threshold] || (scan[:best] + 1)
      if scan[:bucket] >= bounds.size
        return true if families[:complete] || families[:low] < floor

        start_page(train)
        return false
      end

      bucket = families[:buckets][bounds[scan[:bucket]]]
      family = bucket[scan[:index]]
      scan[:index] += 1
      if scan[:index] >= bucket.size
        scan[:bucket] += 1
        scan[:index] = 0
      end
      return true if family[:bound] < floor

      expand(train, family, scan[:threshold], scan[:best]) do |entry|
        entry[:bypasses] = family[:bypasses]
        scan[:best] = entry[:revenue] if entry[:revenue] > scan[:best]
        best = @best_entries[scan[:train_index]]
        @best_entries[scan[:train_index]] = entry if !best || entry[:revenue] > best[:revenue]
        scan[:found][entry[:key]] ||= entry if scan[:found]
      end
      false
    end

    def scans_finished
      case @stage
      when :singles
        @singles = @scans.map { |scan| scan[:best] }
        @factor = 0
        start_scans(:factor, factor_thresholds(@singles, LOWER_BOUND_FACTORS[0]))
      when :factor
        finish_factor
      when :final
        finish_search(@scans.map { |scan| scan[:found].values })
      end
    end

    def finish_factor
      thresholds = @scans.map { |scan| scan[:threshold] }
      found = @scans.map { |scan| scan[:found].values }
      lower = lower_bound(found)
      total = @singles.sum
      @needed = @singles.map { |single| [lower - (total - single) - @combination_bonus, 0].max }
      unless final_thresholds?(@needed, thresholds, @singles, @factor)
        @factor += 1
        start_scans(:factor, factor_thresholds(@singles, LOWER_BOUND_FACTORS[@factor]))
        return
      end

      return finish_search(found) if @needed.each_with_index.none? { |need, index| need < thresholds[index] }

      start_scans(:final, @needed)
    end

    def finish_search(found)
      @result = {}
      @trains.each_with_index do |train, index|
        entries = found[index].select { |entry| entry[:revenue] >= @needed[index] }
        @result[train] = entries.map { |entry| entry[:connection] }
      end
      @stage = :done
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

    def add_known_node(node)
      return if @known[node]

      @known[node] = true
      @nodes << node
      @cities << node unless town_stop?(node)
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
            if town_stop?(node)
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
      {
        id: @leg_count,
        paths: paths,
        towns: towns,
        keys: track_keys(paths),
        hexes: paths.map(&:hex).uniq,
        tracks: paths.map(&:track).uniq,
        town_visits: visits(towns),
      }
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
      revenues = @revenues[train_key(train)] ||= {}
      revenues[node] ||= node.route_revenue(@phase, train) + @game.auto_router_stop_bonus_bound(@corporation, train, node)
    end

    def leg_value(leg, train)
      leg_towns_value(leg, train) + leg_hexes_value(leg, train)
    end

    def leg_towns_value(leg, train)
      values = @leg_values[train_key(train)] ||= {}
      values[leg[:id]] ||= towns_value(leg, train)
    end

    def leg_hexes_value(leg, train)
      values = @leg_hex_values[train_key(train)] ||= {}
      values[leg[:id]] ||= hexes_value(leg, train)
    end

    def sorted_legs(legs, train)
      cache = @sorted_legs[train_key(train)] ||= {}
      cache[legs.object_id.to_s] ||= runnable_legs(legs, train).sort_by { |leg| -leg_value(leg, train) }
    end

    def runnable_legs(legs, train)
      skipped = @game.skip_route_track_type(train)
      return legs unless skipped

      legs.reject { |leg| leg[:tracks].include?(skipped) }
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
      leg[:hexes].each { |hex| sum += @game.auto_router_hex_bonus_bound(@corporation, train, hex) }
      sum
    end

    def best_hexes(legs, train)
      cache = @best_hexes[train_key(train)] ||= {}
      cache[legs.object_id.to_s] ||= legs.map { |leg| hexes_value(leg, train) }.max || 0
    end

    def best_towns(legs, train)
      cache = @best_towns[train_key(train)] ||= {}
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

    def town_cap(train, cities)
      caps = @town_caps[train_key(train)] ||= {}
      return caps[cities] if caps.key?(cities)

      slots = free_towns? ? nil : town_slots(train, cities)
      caps[cities] = slots && sorted_town_revenues(train).take(slots).sum
    end

    def town_slots(train, cities)
      size = limit(train)[:stops]
      slots = size == Float::INFINITY ? nil : size - cities
      allowance = @game.auto_router_town_allowance(train, cities)
      slots = allowance if allowance && (!slots || allowance < slots)
      slots && [slots, 0].max
    end

    def sorted_town_revenues(train)
      @town_revenues[train_key(train)] ||=
        @nodes.select { |node| town_stop?(node) }.map { |town| revenue(town, train) }.sort.reverse
    end

    def capped_towns(train, cities, towns)
      cap = town_cap(train, cities)
      cap && cap < towns ? cap : towns
    end

    def tokened?(node)
      @tokened.fetch(node) { @tokened[node] = @game.city_tokened_by?(node, @corporation) }
    end

    def town_stop?(node)
      node.town? || node.pass?
    end

    def free_towns?
      return @free_towns unless @free_towns.nil?

      @free_towns = @nodes.any? { |node| town_stop?(node) && node.visit_cost.zero? }
    end

    def free_cities?
      return @free_cities unless @free_cities.nil?

      @free_cities = @nodes.any? { |node| !town_stop?(node) && node.visit_cost.zero? }
    end

    def visits(nodes)
      sum = 0
      index = 0
      while index < nodes.size
        sum += nodes[index].visit_cost
        index += 1
      end
      sum
    end

    def paid_towns(state)
      slots = free_towns? ? nil : town_slots(state[:train], state[:seq_visits])
      revenues = state[:towns].keys.map { |town| revenue(town, state[:train]) }
      return revenues.sum unless slots

      revenues.sort.reverse.take(slots).sum
    end

    def limit(train)
      @limits[train_key(train)] ||= @game.auto_router_family_limit(train)
    end

    def bound(train, value, first, last)
      bounds = @bounds[train_key(train)] ||= {}
      ends = bounds[first] ||= {}
      revenue_bound = ends[last] ||= @game.auto_router_revenue_bound(@corporation, train, first, last)
      (value * revenue_bound[:multiplier]) + revenue_bound[:bonus]
    end

    def add_families(train, seq, sum, extras)
      first = seq[0]
      last = seq[-1]
      add_family(train, seq, family_value(train, seq, sum, extras, []), nil, nil)
      last_tails = @tails[last] || []
      first_tails = @tails[first] || []
      last_bypass = seq.size > 1 && blocked?(last) ? 1 : 0
      first_bypass = blocked?(first) ? 1 : 0
      last_tail = !last_tails.empty? && !last.offboard? && @bypassed + last_bypass <= @bypasses
      first_tail = !first_tails.empty? && !first.offboard? && @bypassed + first_bypass <= @bypasses
      add_family(train, seq, family_value(train, seq, sum, extras, [last_tails]), nil, last) if last_tail
      add_family(train, seq, family_value(train, seq, sum, extras, [first_tails]), first, nil) if first_tail && seq.size > 1
      return if !first_tail || !last_tail || @bypassed + first_bypass + last_bypass > @bypasses

      add_family(train, seq, family_value(train, seq, sum, extras, [first_tails, last_tails]), first, last)
    end

    def blocked?(node)
      @blocked.fetch(node) do
        @blocked[node] = !@walk_corporation.nil? && @game.auto_router_city_blocked?(node, @walk_corporation)
      end
    end

    def family_value(train, seq, sum, extras, tails)
      towns, hexes = extras
      tails.each do |legs|
        towns += best_towns(legs, train)
        hexes += best_hexes(legs, train)
      end
      sum + capped_towns(train, visits(seq), towns) + hexes
    end

    def add_family(train, seq, value, start_tail, end_tail)
      bypasses = @bypassed
      bypasses += 1 if start_tail && blocked?(seq[0])
      bypasses += 1 if end_tail && seq.size > 1 && blocked?(seq[-1])
      family_bound = bound(train, value, seq[0], seq[-1])
      return if family_bound <= @page[:low] || family_bound > @page[:high]

      store_family({ bound: family_bound, seq: seq.dup, start_tail: start_tail, end_tail: end_tail, bypasses: bypasses })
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
      remaining_towns = Array.new(parts.size + 1, 0)
      remaining_hexes = Array.new(parts.size + 1, 0)
      (parts.size - 1).downto(0) do |part|
        remaining_towns[part] = remaining_towns[part + 1] + best_towns(parts[part], train)
        remaining_hexes[part] = remaining_hexes[part + 1] + best_hexes(parts[part], train)
      end
      state = {
        train: train,
        seq: seq,
        parts: parts,
        cities: cities,
        cap: town_cap(train, visits(seq)),
        seq_visits: visits(seq),
        town_visits: 0,
        remaining_towns: remaining_towns,
        remaining_hexes: remaining_hexes,
        threshold: threshold,
        best: best,
        size: limit(train)[:stops],
        tail_pair: seq.size == 1,
        used: {},
        towns: {},
        paths: [],
      }
      choose(state, 0, 0, 0, &block)
    end

    def upper_bound(state, towns, hexes)
      cap = state[:cap]
      towns = cap if cap && cap < towns
      bound(state[:train], state[:cities] + towns + hexes, state[:seq][0], state[:seq][-1])
    end

    def below?(state, upper)
      state[:threshold] ? upper < state[:threshold] : upper <= state[:best]
    end

    def choose(state, part, towns, hexes, &block)
      state[:seq]
      return if state[:size] != Float::INFINITY && state[:seq_visits] + state[:town_visits] > state[:size]
      return if below?(state, upper_bound(state, towns + state[:remaining_towns][part], hexes + state[:remaining_hexes][part]))

      if part == state[:parts].size
        upper = upper_bound(state, paid_towns(state), hexes)
        return if below?(state, upper)

        paths = state[:paths]
        return unless (route_connection = connection(paths))

        evaluate(state[:train], route_connection, path_key(paths)) do |entry|
          raise BoundExceeded, "#{entry[:revenue]} exceeds bound #{upper}" if entry[:revenue] > upper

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
        leg_towns = towns + leg_towns_value(leg, state[:train])
        leg_hexes = hexes + leg_hexes_value(leg, state[:train])
        all_towns = leg_towns + state[:remaining_towns][part + 1]
        if below?(state, upper_bound(state, all_towns, leg_hexes + state[:remaining_hexes][part + 1]))
          break if !state[:cap] || all_towns <= state[:cap]

          next
        end
        next if conflicts?(state, leg)
        next if state[:tail_pair] && part == 1 && leg[:id] <= state[:first_leg]

        state[:first_leg] = leg[:id] if part.zero?
        leg[:keys].each { |key| state[:used][key] = true }
        leg[:towns].each { |town| state[:towns][town] = true }
        state[:town_visits] += leg[:town_visits]
        added = leg[:paths].size
        state[:paths].concat(leg[:paths])
        choose(state, part + 1, leg_towns, leg_hexes, &block)
        state[:paths].pop(added)
        leg[:keys].each { |key| state[:used].delete(key) }
        leg[:towns].each { |town| state[:towns].delete(town) }
        state[:town_visits] -= leg[:town_visits]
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
      paths.map(&:object_id).join(',')
    end

    def evaluate(train, connection, key)
      evaluated = @evaluated[train_key(train)] ||= {}
      result = evaluated[key] ||= revenue_and_keys(train, connection)
      return unless result[:revenue]

      yield({
        key: key,
        train: train,
        group: train_group(train),
        connection: connection,
        revenue: result[:revenue],
        keys: result[:keys],
      })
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
      paths.each do |path|
        if path.path?
          chain << path
          a, b = path.nodes
          next if !a && !b

          if a && b
            left = a
            right = b
          elsif !left
            left = a || b
            next
          else
            right = a || b
          end
          chains << { nodes: [left, right], paths: chain }
          left = nil
          right = nil
          chain = []
        else
          chain = []
          left = nil
          right = nil
          chains << path.chain
        end
      end
      oriented_connection(chains)
    end

    def oriented_connection(chains)
      result = []
      index = 0
      while index < chains.size
        left, right = chains[index][:nodes]
        if index.zero?
          following = chains[1] && chains[1][:nodes]
          left, right = right, left if following && following.include?(left) && !following.include?(right)
        else
          previous = result[-1][:right]
          left, right = right, left if right == previous && left != previous
          return if left != previous
        end
        result << { left: left, right: right, chain: chains[index] }
        index += 1
      end
      result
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
        next if taken?(search[:used], entry)

        take!(search[:used], entry)
        search[:chosen] << entry
        search_combination(search, index + 1, sum + entry[:revenue], bypasses + entry[:bypasses])
        search[:chosen].pop
        release!(search[:used], entry)
      end
      search_combination(search, index + 1, sum, bypasses) if sum + search[:rest][index + 1] > search[:best]
    end

    def greedy_revenue(found, rest, first)
      used = {}
      chosen = [first]
      take!(used, first)
      rest.each do |index|
        partner = best_partner(found[index], used, chosen)
        next unless partner

        take!(used, partner)
        chosen << partner
      end
      combination_revenue(chosen)
    end

    def best_partner(entries, used, chosen)
      candidates = entries.reject { |entry| taken?(used, entry) }.sort_by { |entry| -entry[:revenue] }
      tried = 0
      while tried < candidates.size && tried < LOWER_BOUND_CANDIDATES
        return candidates[tried] if combination_revenue(chosen + [candidates[tried]])

        tried += 1
      end
      candidates.first
    end

    def train_group(train)
      @train_groups.fetch(train) { @train_groups[train] = autoroute_group(train) }
    end

    def autoroute_group(train)
      groups = @game.class::TRAIN_AUTOROUTE_GROUPS
      return 0 unless groups
      return @trains.index(train) if groups == :each_train_separate

      (groups.index { |group| group.include?(train.name) } || -1) + 1
    end

    def taken?(used, entry)
      group_used = used[entry[:group]]
      return false unless group_used

      keys = entry[:keys]
      index = 0
      while index < keys.size
        return true if group_used[keys[index]]

        index += 1
      end
      false
    end

    def take!(used, entry)
      group_used = used[entry[:group]] ||= {}
      entry[:keys].each { |key| group_used[key] = true }
    end

    def release!(used, entry)
      group_used = used[entry[:group]]
      entry[:keys].each { |key| group_used.delete(key) }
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
