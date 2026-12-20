# frozen_string_literal: true

require 'spec_helper'
require 'engine/auto_router'

describe Engine::RouteFamilySearch do
  def best_routes(router, trains, train_routes)
    lists = trains.map { |train| (train_routes[train] || []).sort_by { |route| -route.revenue } }
    rest = Array.new(lists.size + 1, 0)
    (lists.size - 1).downto(0) { |index| rest[index] = rest[index + 1] + (lists[index].first&.revenue || 0) }
    best = [0, []]
    search = lambda do |index, sum, chosen|
      if index == lists.size
        revenue = chosen.empty? ? 0 : router.real_revenue(chosen.map(&:clone))
        expect(revenue).to be <= chosen.sum(&:revenue)
        best = [revenue, chosen.dup] if revenue > best[0]
        return
      end
      lists[index].each do |route|
        break if sum + route.revenue + rest[index + 1] <= best[0]

        search.call(index + 1, sum + route.revenue, chosen + [route])
      end
      search.call(index + 1, sum, chosen) if sum + rest[index + 1] > best[0]
    end
    search.call(0, 0, [])
    best
  end

  def searches(fixture, actions)
    data = JSON.parse(File.read(fixture, encoding: 'UTF-8'))
    ids = data['actions'].map { |action| action['id'] }
    actions.map do |action|
      game = Engine::Game.load(data, at_action: ids[ids.index(action) - 1])
      corporation = game.round.active_step.current_entity
      [game, corporation, game.route_trains(corporation).sort_by(&:price)]
    end
  end

  {
    'public/fixtures/18NewEngland/73885.json' => [320, 410, 593],
    'public/fixtures/1870/1870_game_end_bank.json' => [875, 1137],
    'public/fixtures/1817/16281.json' => [766, 779],
    'public/fixtures/18EU/74045.json' => [649, 660],
    'public/fixtures/1882/1882_game_end_stock_market.json' => [646],
    'public/fixtures/18Ardennes/18Ardennes_game_end_bank.json' => [359, 463],
    'public/fixtures/1841/1841_game_end_bank.json' => [779],
    'public/fixtures/1828Games/23366.json' => [119],
    'public/fixtures/1880/1.json' => [374],
    'public/fixtures/18Ireland/18Ireland_game_end_stock_market.json' => [640],
    'public/fixtures/18Mag/hs_puhjabag_1762198060.json' => [928],
    'public/fixtures/18Rhl/18Rhl_game_end_bank.json' => [187],
  }.each do |fixture, actions|
    it "finds the same best revenue as the path walk in #{fixture}" do
      searches(fixture, actions).each do |game, corporation, trains|
        router = Engine::AutoRouter.new(game)
        families, = router.path(trains, corporation)
        expect(router.families_used).to be(true)

        allow(game).to receive(:auto_router_families?).and_return(false)
        walker = Engine::AutoRouter.new(game)
        walk, = walker.path(trains, corporation)

        expect(best_routes(router, trains, families)[0]).to eq(best_routes(walker, trains, walk)[0])
      end
    end
  end

  it 'passes one tokened-out city in 1860 and the engine accepts the routes' do
    fixture = 'public/fixtures/1860/1860_game_end_bank.json'
    data = JSON.parse(File.read(fixture, encoding: 'UTF-8'))
    ids = data['actions'].map { |action| action['id'] }
    [[626, 350], [633, 450]].each do |action_id, revenue|
      game, corporation, trains = searches(fixture, [action_id]).first
      router = Engine::AutoRouter.new(game)
      families, = router.path(trains, corporation)
      revenue_found, best = best_routes(router, trains, families)
      expect(revenue_found).to eq(revenue)

      best.each { |route| route.routes = best }
      action = Engine::Action::RunRoutes.new(corporation, routes: best, extra_revenue: 0, subsidy: 0).to_h
      action['routes'].each { |route| route.delete('revenue') }
      replay = Engine::Game.load(data, at_action: ids[ids.index(action_id) - 1], strict: true)
      expect { replay.process_action(Engine::Action::Base.action_from_h(action, replay)) }.not_to raise_error
    end
  end

  def family_routes(fixture, action)
    game, corporation, trains = searches(fixture, [action]).first
    connections = described_class.new(game, corporation).train_connections(trains)
    trains.to_h do |train|
      routes = connections[train].map do |connection|
        route = Engine::Route.new(game, game.phase, train, connection_data: connection)
        route.routes = [route]
        route
      end
      [train, routes]
    end
  end

  it 'finds routes that start with a tail whose first track joins a halt to a city' do
    routes = family_routes('public/fixtures/1860/1860_game_end_stock_market.json', 94)
    best = routes.values.flatten.map { |route| route.revenue(suppress_check_route_combination: true) }.max
    expect(best).to eq(70)
  end

  it 'finds routes with one city and a town on each side' do
    routes = family_routes('public/fixtures/1870/game-end-market-400.json', 169)
    stops = routes.values.flatten.map { |route| route.visited_stops.map { |stop| stop.hex.id } }
    expect(stops).to include(%w[B7 B9 A10]).or include(%w[A10 B9 B7])
  end

  it 'is opt-in per title' do
    expect(Engine::Game::G1862::Game.new(%w[a b c]).auto_router_families?).to be(false)
    expect(Engine::Game::G1822Africa::Game.new(%w[a b c]).auto_router_families?).to be(false)
  end
end
