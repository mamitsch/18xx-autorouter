# frozen_string_literal: true

require 'spec_helper'
require './spec/support/route_family_helpers'

describe Engine::Game::G1860::Game do
  include RouteFamilyHelpers

  it 'passes one tokened-out city and the engine accepts the routes' do
    fixture = 'public/fixtures/1860/1860_game_end_bank.json'
    data = JSON.parse(File.read(fixture, encoding: 'UTF-8'))
    ids = data['actions'].map { |action| action['id'] }
    [[626, 350], [633, 450]].each do |action_id, revenue|
      game, corporation, trains = route_family_searches(fixture, [action_id]).first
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

  it 'finds routes that start with a tail whose first track joins a halt to a city' do
    routes = family_routes('public/fixtures/1860/1860_game_end_stock_market.json', 94)
    best = routes.values.flatten.map { |route| route.revenue(suppress_check_route_combination: true) }.max
    expect(best).to eq(70)
  end
end
