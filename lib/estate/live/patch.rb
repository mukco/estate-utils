# frozen_string_literal: true

module Estate
  module Live
    # One change to a document, in ESPN's words: an operation and the way down.
    module Patch
      module_function

      def steps(path) = path.to_s.delete_prefix("/").split("/").map { _1.gsub("~1", "/").gsub("~0", "~") }

      def apply(root, steps, patch)
        *way, last = steps
        target = way.reduce(root) { |node, step| node.is_a?(Array) ? node[Integer(step, 10)] : node[step] }
        raise Lost, "no #{patch["path"]}" if target.nil?

        if target.is_a?(Array) then in_list(target, last, patch)
        elsif patch["op"] == "remove" then target.delete(last)
        else target[last] = patch["value"]
        end
      rescue ArgumentError, TypeError, NoMethodError, IndexError
        raise Lost, "can't follow #{patch["path"]}"
      end

      def in_list(list, last, patch)
        return list.push(patch["value"]) if last == "-"

        at = Integer(last, 10)
        case patch["op"]
        when "add" then list.insert(at, patch["value"])
        when "remove" then list.delete_at(at)
        else list[at] = patch["value"]
        end
      end
    end
  end
end
