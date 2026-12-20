# frozen_string_literal: true

require 'spec_helper'
require 'engine/auto_router'

describe Engine::RouteFamilySearch do
  def best_revenue(router, trains, train_routes)
    best = 0
    combinations = [[]]
    trains.each do |train|
      combinations = combinations.flat_map do |routes|
        [routes] + (train_routes[train] || []).map { |route| routes + [route] }
      end
    end
    combinations.each do |routes|
      next if routes.empty?

      best = [best, router.real_revenue(routes.map(&:clone))].max
    end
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
  }.each do |fixture, actions|
    it "finds the same best revenue as the path walk in #{fixture}" do
      searches(fixture, actions).each do |game, corporation, trains|
        router = Engine::AutoRouter.new(game)
        families, = router.path(trains, corporation)
        expect(router.families_used).to be(true)

        allow(game).to receive(:autoroute_families?).and_return(false)
        walker = Engine::AutoRouter.new(game)
        walk, = walker.path(trains, corporation)

        expect(best_revenue(router, trains, families)).to eq(best_revenue(walker, trains, walk))
      end
    end
  end

  it 'is opt-in per title' do
    expect(Engine::Game::G1889::Game.new(%w[a b c]).autoroute_families?).to be(false)
    expect(Engine::Game::G18NewEnglandNorth::Game.new(%w[a b c]).autoroute_families?).to be(false)
  end
end
