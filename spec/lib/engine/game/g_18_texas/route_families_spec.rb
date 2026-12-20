# frozen_string_literal: true

require 'spec_helper'
require './spec/support/route_family_helpers'

describe Engine::Game::G18Texas::Game do
  include RouteFamilyHelpers

  it 'finds the best routes by route families' do
    expect_families_to_match_walk('public/fixtures/18Texas/65394.json', [329, 355])
  end
end
