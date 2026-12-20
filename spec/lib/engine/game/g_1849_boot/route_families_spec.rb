# frozen_string_literal: true

require 'spec_helper'
require './spec/support/route_family_helpers'

describe Engine::Game::G1849Boot::Game do
  include RouteFamilyHelpers

  it 'finds the best routes by route families' do
    fixture = 'public/fixtures/1849KingdomoftheTwoSicilies/1849KingdomoftheTwoSicilies_game_end_bank.json'
    expect_families_to_match_walk(fixture, [560, 670])
  end
end
