# frozen_string_literal: true

require 'engine/auto_router'

module RouteFamilyHelpers
  def best_routes(router, trains, train_routes, bonus = 0)
    lists = trains.map { |train| (train_routes[train] || []).sort_by { |route| -route.revenue } }
    rest = Array.new(lists.size + 1, 0)
    (lists.size - 1).downto(0) { |index| rest[index] = rest[index + 1] + (lists[index].first&.revenue || 0) }
    best = [0, []]
    search = lambda do |index, sum, chosen|
      if index == lists.size
        revenue = chosen.empty? ? 0 : router.real_revenue(chosen.map(&:clone))
        expect(revenue).to be <= chosen.sum(&:revenue) + bonus
        best = [revenue, chosen.dup] if revenue > best[0]
        return
      end
      lists[index].each do |route|
        break if sum + route.revenue + rest[index + 1] + bonus <= best[0]

        search.call(index + 1, sum + route.revenue, chosen + [route])
      end
      search.call(index + 1, sum, chosen) if sum + rest[index + 1] + bonus > best[0]
    end
    search.call(0, 0, [])
    best
  end

  def route_family_searches(fixture, actions)
    data = JSON.parse(File.read(fixture, encoding: 'UTF-8'))
    ids = data['actions'].map { |action| action['id'] }
    actions.map do |action|
      game = Engine::Game.load(data, at_action: ids[ids.index(action) - 1])
      corporation = game.round.active_step.current_entity
      [game, corporation, game.route_trains(corporation).sort_by(&:price)]
    end
  end

  def family_routes(fixture, action)
    game, corporation, trains = route_family_searches(fixture, [action]).first
    connections = Engine::RouteFamilySearch.new(game, corporation).train_connections(trains)
    trains.to_h do |train|
      routes = connections[train].map do |connection|
        route = Engine::Route.new(game, game.phase, train, connection_data: connection)
        route.routes = [route]
        route
      end
      [train, routes]
    end
  end

  def expect_families_to_match_walk(fixture, actions)
    route_family_searches(fixture, actions).each do |game, corporation, trains|
      router = Engine::AutoRouter.new(game)
      families, = router.path(trains, corporation)
      expect(router.families_used).to be(true)

      allow(game).to receive(:auto_router_families?).and_return(false)
      walker = Engine::AutoRouter.new(game)
      walk, = walker.path(trains, corporation)

      bonus = game.auto_router_combination_bonus_bound(corporation, trains)
      expect(best_routes(router, trains, families, bonus)[0]).to eq(best_routes(walker, trains, walk, bonus)[0])
    end
  end
end
