# frozen_string_literal: true

require "set"
require "rubocop"

module RuboCop
  module Cop
    module Custom
      # Flags a service method whose lazy +ActiveRecord::Relation+ result escapes
      # the tenant block without being materialized first.
      #
      # Tenant isolation is Postgres RLS, and the GUC `app.business_id` is only set
      # inside `Tenancy.with_business(business)`. A relation that leaves that block
      # -- most commonly by being placed straight into the Hash a service returns --
      # is evaluated later against an unset GUC, and PostgreSQL raises
      # `PG::InvalidTextRepresentation: invalid input syntax for type uuid: ""`.
      #
      # A relation that is *consumed* inside the service (aggregated with `.count`,
      # `.sum`, fed to `.where(id: ...)`, ...) is fine and idiomatic; only one that
      # reaches the caller is a violation. So this cop does not fire on every
      # relation-returning method. It fires when:
      #
      #   1. a *public* method's return value is a relation (the caller receives it
      #      directly), or
      #   2. a relation-returning method's result is embedded into a Hash/Array that
      #      another method returns (the `shifts: shifts(window)` shape).
      #
      # @example
      #   # bad -- `shifts` reaches the caller inside the returned Hash
      #   def to_h
      #     { shifts: shifts(window) }
      #   end
      #   def shifts(window)
      #     business.cash_registers.where(...).order(opened_at: :asc)
      #   end
      #
      #   # good -- materialized inside the tenant block
      #   def shifts(window)
      #     business.cash_registers.where(...).order(opened_at: :asc).to_a
      #   end
      #
      class TenantRelationMaterialization < Base
        MSG = "Service method `%<name>s` lets a lazy ActiveRecord::Relation escape " \
              "the tenant block. Materialize it (`.to_a`) inside `Tenancy.with_business`."

        # Methods that build/return a lazy relation.
        RELATION_METHODS = %i[
          all none where rewhere order reorder joins left_joins left_outer_joins
          includes preload eager_load references select reselect group regroup
          having limit offset distinct unscope merge not or and readonly lock
          extending strict_loading in_order_of excluding without from
        ].freeze

        # Methods that realize a relation into concrete data. `select`/`filter` are
        # only materializing when given a block (`relation.select { ... }`); without
        # a block they are relation builders and live in RELATION_METHODS.
        MATERIALIZERS = %i[
          to_a to_ary to_sql load records pluck pick ids count sum minimum maximum
          average size length first last take find find_by find_by! find_each
          find_in_batches each map flat_map collect exists? any? empty? none?
          one? many? destroy_all update_all delete_all touch_all delete_by
          to_h group_by index_with partition reduce inject each_with_object to_set
          to_json as_json transform_values distinct_count
        ].freeze

        BLOCK_MATERIALIZERS = %i[select filter filter_map].freeze

        def on_class(node)
          methods = collect_methods(node)
          return if methods.empty?

          relation_methods = relation_method_closure(methods)
          return if relation_methods.empty?

          escaped = escaped_relation_names(methods, relation_methods)
          methods.each do |method|
            next unless escaped.include?(method[:name])

            add_offense(method[:node], message: format(MSG, name: method[:name]))
          end
        end

        private

        def collect_methods(class_node)
          visibility = :public
          methods = []

          statements_of(class_node.body).each do |statement|
            if visibility_modifier?(statement)
              visibility = statement.method_name
            elsif statement.def_type? || statement.defs_type?
              methods << {
                name: statement.method_name,
                node: statement,
                visibility: visibility,
                body: statement.body
              }
            end
          end

          methods
        end

        def visibility_modifier?(node)
          node.send_type? && node.receiver.nil? && %i[private protected public].include?(node.method_name)
        end

        def statements_of(body)
          return [] if body.nil?

          body.begin_type? ? body.children : [ body ]
        end

        # --- relation detection ------------------------------------------------

        # Methods whose return value is a relation, closed under "returns the
        # result of another relation-returning method".
        def relation_method_closure(methods)
          known = Set.new
          loop do
            added = methods.select do |method|
              !known.include?(method[:name]) && relation_returning?(method, known)
            end
            break if added.empty?

            added.each { |method| known << method[:name] }
          end
          known
        end

        def relation_returning?(method, known)
          return_expressions(method[:body]).any? { |tail| relation_expr?(tail, known) }
        end

        def return_expressions(body)
          return [] if body.nil?

          tails = [ tail_of(body) ]
          body.each_descendant(:return) { |node| node.children.each { |arg| tails << arg if arg } }
          tails.compact
        end

        def tail_of(body)
          return nil if body.nil?

          body.begin_type? ? body.children.last : body
        end

        def relation_expr?(node, known)
          return false unless node.is_a?(RuboCop::AST::Node)

          case node.type
          when :send, :csend
            return false if materializer?(node)
            return true if node.receiver.nil? && known.include?(node.method_name)
            return true if RELATION_METHODS.include?(node.method_name) && relation_builder?(node)

            receiver = node.receiver
            receiver ? relation_expr?(receiver, known) : false
          else
            false
          end
        end

        # A relation method only builds a relation when it is actually called as
        # one. A bare zero-argument call with no receiver is a reader whose name
        # merely collides with a builder (`order`, `select`, `all`, `not`, ...).
        def relation_builder?(node)
          !node.receiver.nil? || node.arguments.any? || node.block_literal?
        end

        def materializer?(node)
          name = node.method_name
          return true if MATERIALIZERS.include?(name)
          return true if BLOCK_MATERIALIZERS.include?(name) && node.block_literal?

          false
        end

        # --- escape detection --------------------------------------------------

        def escaped_relation_names(methods, relation_methods)
          escaped = Set.new

          methods.each do |method|
            # 1. A public method handing a relation straight to its caller.
            escaped << method[:name] if method[:visibility] == :public && relation_returning?(method, relation_methods)

            # 2. A relation-returning method embedded into a returned Hash/Array.
            #    The method that produced the relation is the offender; an inlined
            #    relation chain makes the enclosing method the offender.
            tail = tail_of(method[:body])
            next unless tail.is_a?(RuboCop::AST::Node)
            next unless tail.hash_type? || tail.array_type?

            value_nodes(tail).each do |value|
              next unless value.is_a?(RuboCop::AST::Node)

              if bare_call_to?(value, relation_methods)
                escaped << value.method_name
              elsif relation_expr?(value, relation_methods)
                escaped << method[:name]
              end
            end
          end

          escaped
        end

        def value_nodes(literal)
          literal.children.flat_map do |child|
            child.is_a?(RuboCop::AST::Node) && child.pair_type? ? [ child.value ] : [ child ]
          end
        end

        def bare_call_to?(node, relation_methods)
          node.send_type? && node.receiver.nil? && relation_methods.include?(node.method_name)
        end
      end
    end
  end
end
