# frozen_string_literal: true

require 'spec_helper'
require './spec/support/route_family_helpers'

describe Engine::RouteFamilySearch do
  include RouteFamilyHelpers

  it 'finds the same best revenue as the path walk' do
    expect_families_to_match_walk('public/fixtures/18NewEngland/73885.json', [320, 410, 593])
  end

  it 'is opt-in per title' do
    expect(Engine::Game::G1862::Game.new(%w[a b c]).auto_router_families?).to be(false)
    expect(Engine::Game::G1822Africa::Game.new(%w[a b c]).auto_router_families?).to be(false)
  end
end
