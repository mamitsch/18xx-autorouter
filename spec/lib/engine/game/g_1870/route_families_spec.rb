# frozen_string_literal: true

require 'spec_helper'
require './spec/support/route_family_helpers'

describe Engine::Game::G1870::Game do
  include RouteFamilyHelpers

  it 'finds the best routes by route families' do
    expect_families_to_match_walk('public/fixtures/1870/1870_game_end_bank.json', [875, 1137])
  end

  it 'finds routes with one city and a town on each side' do
    routes = family_routes('public/fixtures/1870/game-end-market-400.json', 169)
    stops = routes.values.flatten.map { |route| route.visited_stops.map { |stop| stop.hex.id } }
    expect(stops).to include(%w[B7 B9 A10]).or include(%w[A10 B9 B7])
  end
end
