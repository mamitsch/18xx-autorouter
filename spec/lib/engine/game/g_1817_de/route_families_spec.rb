# frozen_string_literal: true

require 'spec_helper'
require './spec/support/route_family_helpers'

describe Engine::Game::G1817DE::Game do
  include RouteFamilyHelpers

  it 'finds the best routes by route families' do
    expect_families_to_match_walk('public/fixtures/18DE/18DE_game_end_final_phase.json', [755, 854])
  end
end
